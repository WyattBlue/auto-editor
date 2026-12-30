import std/[algorithm, json, strformat, strutils, tables]
import ../[action, av, ffmpeg, log, media, timeline]
import ../lib/[audioutil, cliputil, lang]
import ../util/[color, rational]

proc addEffect(list: var seq[Action], val: string) {.raises: [AutoEditorError].} =
  ## Add the action `val` holds. A color adjustment's fields are an action
  ## each on the way in; older files hold them in one string, joined by
  ## commas.
  const colorFields = ["brighthue:", "contrast:", "saturation:"]
  var isColor = false
  for field in colorFields:
    if val.startsWith(field): isColor = true
  try:
    if isColor:
      for part in val.split(','): list.addSimplifying parseAction(part)
    else:
      list.addSimplifying parseAction(val)
  except ActionParseError as e: error e.msg

type EffectMemo = Table[seq[string], uint32]
  ## The group each list of effect strings in a timeline came to. A timeline
  ## repeats a few lists across its clips, and parsing one costs far more
  ## than looking it up.

proc frames(node: JsonNode, default: int64, what: string): int64
    {.raises: [AutoEditorError].} =
  ## A frame count or position. One past `maxFrames` is refused here, so
  ## that sums of them can't overflow later.
  result = (if node == nil: default else: node.getBiggestInt(default))
  if result > maxFrames:
    error &"Invalid {what} json value: too large"

proc byStart(track: var seq[Clip]) {.raises: [AutoEditorError].} =
  ## A track's last clip is taken to end it, and its transitions are checked
  ## against its clips in order, so one listed out of order is put right.
  if not track.isSorted(proc (a, b: Clip): int = cmp(a.start, b.start)):
    track.sort(proc (a, b: Clip): int = cmp(a.start, b.start))
  # Two clips can't share a frame of one track: the later one would cover
  # the other, and one inside another would end the track early.
  for i in 1 ..< track.len:
    if track[i].start < track[i - 1].start + track[i - 1].dur:
      error &"Clips on one track overlap at {track[i].start}"

proc parseClip(node: JsonNode, interner: var StringInterner,
    effects: var seq[Actions], index: var EffectIndex, memo: var EffectMemo): Clip
    {.raises: [AutoEditorError].} =
  let srcNode = node{"src"}
  if srcNode != nil and srcNode.kind == JNull:
    result.src = nil # synthesized base clip: a render canvas with no media
  else:
    let srcVal = srcNode.getStr("")
    if srcVal == "":
      error "Invalid src json value"
    result.src = interner.intern(srcVal)

  result.start = node{"start"}.frames(-1, "start")
  result.dur = node{"dur"}.frames(-1, "dur")
  result.offset = node{"offset"}.frames(-1, "offset")
  if result.start < 0:
    error "Invalid start json value"
  if result.dur <= 0:
    error "Invalid dur json value"
  if result.offset < 0:
    error "Invalid offset json value"

  let streamVal = node{"stream"}.getInt(0)
  if streamVal > 1000 or streamVal < 0:
    error &"Invalid stream: {streamVal}"

  result.stream = streamVal.int16

  var group = aNil
  let effectsNode = node{"effects"}
  if effectsNode != nil and effectsNode.kind == JArray:
    var strs = newSeqOfCap[string](effectsNode.len)
    for effectNode in effectsNode:
      strs.add effectNode.getStr()
    memo.withValue(strs, known):
      result.effects = known[]
      return
    var list: seq[Action]
    for effectStr in strs:
      if effectStr == "cut":
        group = aCut
        break
      elif effectStr != "nil":
        list.addEffect effectStr
    if group.isEmpty:
      try: group = newActions(list)
      except ActionParseError: error "Too many actions"
    result.effects = index.intern(effects, group)
    memo[strs] = result.effects
    return

  result.effects = index.intern(effects, group)

func clampEase(v: float): float32 {.inline.} =
  if v != v: defaultEase else: float32(clamp(v, 0.0, 100.0))

proc parseTransition(node: JsonNode): Transition {.raises: [AutoEditorError].} =
  let kind = node{"kind"}.getStr("")
  if not parseTransitionKind(kind, result.kind):
    error &"Unsupported transition kind: '{kind}'"
  result.at = node{"at"}.frames(-1, "transition at")
  result.dur = node{"dur"}.frames(-1, "transition dur")
  if result.at < 0 or result.dur <= 0:
    error "Invalid transition timing"
  case node{"alignment"}.getStr("")
  of "start": result.alignment = taStart
  of "center": result.alignment = taCenter
  of "end": result.alignment = taEnd
  else: error "Invalid transition alignment"
  result.easeIn = clampEase(node{"easeIn"}.getFloat(defaultEase))
  result.easeOut = clampEase(node{"easeOut"}.getFloat(defaultEase))

proc parseTransitions(node: JsonNode,
    trackCount: int): seq[seq[Transition]] {.raises: [AutoEditorError].} =
  if node == nil: return
  if node.kind != JArray or node.len != trackCount:
    error "Transition track count must match media track count"
  for trackNode in node:
    if trackNode.kind != JArray: error "Transition tracks must be arrays"
    var track: seq[Transition]
    for transitionNode in trackNode: track.add parseTransition(transitionNode)
    result.add track

proc parseV3*(jsonNode: JsonNode, interner: var StringInterner): v3 {.raises: [AutoEditorError].} =
  let tbString = jsonNode{"timebase"}.getStr("")
  if tbString == "":
    error "Expected 'timebase' key to exist"
  result.tb = try: toAVRational(tbString) except ValueError as e: error e.msg
  if not result.tb.isValid:
    error "Invalid timebase json value"

  let srVal = jsonNode{"samplerate"}.getInt(0)
  if srVal < minSampleRate or srVal > maxSampleRate:
    error "Invalid samplerate json value"
  result.sr = srVal.cint

  let bgNode = jsonNode{"background"}
  if bgNode == nil:
    error "Expected 'background' key to exist"
  if bgNode.kind != JString:
    error "Expected 'background' key to be a string"
  result.bg = (
    try: parseColor(bgNode.getStr())
    except ValueError as e: error e.msg
  )

  result.layout = initLayout(jsonNode{"layout"}.getStr(""))

  let resArray = jsonNode{"resolution"}
  if resArray == nil:
    error "Expected 'resolution' to exist"
  if resArray.kind != JArray:
    error "Expected 'resolution' to be an array"
  if resArray.len >= 2:
    let w = resArray[0].getInt()
    let h = resArray[1].getInt()
    if w < 2 or w > high(int32).int or h < 2 or h > high(int32).int or
        ((w or h) and 1) != 0:
      error "Resolution must be even and >= 2"
    result.res = (w.int32, h.int32)
  else:
    error "Expected two elements in 'resolution' key"

  result.effects = @[]
  var effectIndex: EffectIndex
  var effectMemo: EffectMemo

  let vNode = jsonNode{"v"}
  if vNode != nil and vNode.kind == JArray:
    for trackNode in vNode:
      # An empty layer is malformed: downstream indexing (base layer,
      # stream mapping) assumes every layer holds at least one clip.
      if trackNode.kind != JArray or trackNode.len == 0:
        error "'v' layers must be non-empty arrays"
      var track: seq[Clip]
      for videoNode in trackNode:
        track.add(parseClip(videoNode, interner, result.effects, effectIndex, effectMemo))
      track.byStart()
      result.v.add track

  # Parse audio tracks
  let aNode = jsonNode{"a"}
  if aNode != nil and aNode.kind == JArray:
    for trackNode in aNode:
      if trackNode.kind != JArray or trackNode.len == 0:
        error "'a' layers must be non-empty arrays"
      var track: seq[Clip]
      for audioNode in trackNode:
        track.add(parseClip(audioNode, interner, result.effects, effectIndex, effectMemo))
      track.byStart()
      result.a.add track

  # Subtitle streams carried through the cuts, indexed like the sources'
  # subtitle streams.
  let sNode = jsonNode{"sidecar"}
  if sNode != nil and sNode.kind == JArray:
    for trackNode in sNode:
      if trackNode.kind != JArray or trackNode.len == 0:
        error "'sidecar' layers must be non-empty arrays"
      var track: seq[Clip]
      for clipNode in trackNode:
        track.add(parseClip(clipNode, interner, result.effects, effectIndex, effectMemo))
      track.byStart()
      result.s.add track

  let cNode = jsonNode{"c"}
  if cNode != nil and cNode.kind == JArray:
    for trackNode in cNode:
      if trackNode.kind != JObject:
        error "'c' tracks must be objects"
      var track = CaptionTrack(lang: toLang(trackNode{"lang"}.getStr("")))
      let cues = trackNode{"cues"}
      if cues == nil or cues.kind != JArray or cues.len == 0:
        error "'c' tracks need a non-empty 'cues' array"
      for cueNode in cues:
        let textNode = cueNode{"text"}
        if textNode == nil or textNode.kind != JString:
          error "Caption cues need a 'text' string"
        let cue = Caption(start: cueNode{"start"}.frames(-1, "caption start"),
          dur: cueNode{"dur"}.frames(-1, "caption dur"), text: textNode.getStr)
        if cue.start < 0:
          error "Invalid caption start json value"
        if cue.dur <= 0:
          error "Invalid caption dur json value"
        track.cues.add cue
      result.c.add track

  let markersNode = jsonNode{"markers"}
  if markersNode != nil:
    if markersNode.kind != JArray: error "'markers' must be an array"
    var unknownColors = 0
    for m in markersNode:
      if m.kind != JObject: error "'markers' entries must be objects"
      var marker = Marker(start: m{"start"}.frames(-1, "marker start"),
        dur: m{"dur"}.frames(0, "marker dur"), name: m{"name"}.getStr(""),
        note: m{"note"}.getStr(""))
      if marker.start < 0:
        error "Invalid marker start json value"
      if marker.dur < 0:
        error "Invalid marker dur json value"
      # One odd color shouldn't fail a whole file; it gets the default.
      let colorNode = m{"color"}
      if colorNode != nil and not toMarkerColor(colorNode.getStr(""), marker.color):
        inc unknownColors
      result.markers.add marker
    if unknownColors > 0:
      warning &"{unknownColors} marker(s) with an unknown color made {mcBlue}"

  let langsNode = jsonNode{"langs"}
  if langsNode != nil and langsNode.kind == JArray:
    for trackNode in langsNode:
      result.langs.add toLang(trackNode.getStr())

  if result.langs.len > result.v.len + result.a.len:
    result.langs.setLen(result.v.len + result.a.len)

  while result.langs.len < result.v.len + result.a.len:
    result.langs.add ['u', 'n', 'd', '\0']

  let transitions = jsonNode{"transitions"}
  if transitions != nil:
    if transitions.kind != JObject: error "'transitions' must be an object"
    result.vt = parseTransitions(transitions{"v"}, result.v.len)
    result.at = parseTransitions(transitions{"a"}, result.a.len)

  let tf = jsonNode{"templateFile"}.getStr("")
  result.templateFile = if tf != "": interner.intern(tf) else: result.firstSource
  result.updateNumberOfSrc()
  result.validateTransitions()


proc parseV2*(jsonNode: JsonNode, interner: var StringInterner,
    probes: Probes = nil): v3 {.raises: [AutoEditorError].} =
  let input = jsonNode{"source"}.getStr("")
  if input == "":
    error "source is a required field"

  let ptrInput = intern(interner, input)
  var effects: seq[Actions]
  var clips: seq[Clip2]

  let tbString = jsonNode{"tb"}.getStr("")
  if tbString == "":
    error "Expected 'tb' key to exist"
  let tb = try: toAVRational(tbString) except ValueError as e: error e.msg
  if not tb.isValid:
    error "Invalid timebase json value"

  # De-duplication moves entries, so remember where each file index landed;
  # clip references are remapped through indexMap below.
  var indexMap: seq[uint32]
  var effectIndex: EffectIndex
  let effectsNode = jsonNode{"effects"}
  if effectsNode != nil and effectsNode.kind == JArray:
    for effectNode in effectsNode:
      var group = aNil
      if effectNode.kind == JArray:
        var list: seq[Action]
        for actionNode in effectNode:
          let s = actionNode.getStr()
          if s == "cut":
            group = aCut
            break
          elif s != "nil":
            list.addEffect s
        if group.isEmpty:
          try: group = newActions(list)
          except ActionParseError: error "Too many actions"
      else:
        error "effects must be a list of lists"

      indexMap.add effectIndex.intern(effects, group)

  let clipsNode = jsonNode{"clips"}
  if clipsNode != nil and clipsNode.kind == JArray:
    for chunkNode in clipsNode:
      if chunkNode.kind == JArray and chunkNode.len >= 3:
        let start: int64 = chunkNode[0].frames(0, "clip start")
        let `end`: int64 = chunkNode[1].frames(0, "clip end")
        if start < 0 or `end` <= start:
          error "Invalid clip: start must come before end"
        let effIdx = chunkNode[2].getBiggestInt()
        if effIdx < 0 or effIdx >= indexMap.len:
          error "Invalid effect index"
        clips.add Clip2(start: start, `end`: `end`, effect: indexMap[effIdx])

  let mi = probes.probe(input)
  result = toNonLinear2(ptrInput, tb, mi, clips, effects)


proc parseV1*(jsonNode: JsonNode, interner: var StringInterner,
    probes: Probes = nil): v3 {.raises: [AutoEditorError].} =
  let input = jsonNode{"source"}.getStr("")
  if input == "":
    error "source is a required field"
  let ptrInput = intern(interner, input)

  let chunksNode = jsonNode{"chunks"}
  if chunksNode == nil:
    error "chunks is a required field"
  if chunksNode.kind != JArray:
    error "chunks must be an array"

  var chunks = newSeqOfCap[(int64, int64, float64)](chunksNode.len)
  for chunkNode in chunksNode:
    if chunkNode.kind != JArray or chunkNode.len != 3:
      error "Invalid chunk structure"
    let start: int64 = chunkNode[0].frames(0, "chunk start")
    let `end`: int64 = chunkNode[1].frames(0, "chunk end")
    if start < 0 or `end` <= start:
      error "Invalid chunk: start must come before end"
    let speed = chunkNode[2].getFloat()
    chunks.add (start, `end`, speed)

  let mi = probes.probe(input)
  var tb: AVRational
  let tbString = jsonNode{"timebase"}.getStr("")
  if tbString != "":
    tb = try: toAVRational(tbString) except ValueError as e: error e.msg
    if not tb.isValid:
      error "Invalid timebase json value"
  elif mi.v.len > 0:
    tb = makeSaneTimebase(mi.v[0].avgRate)
  else:
    tb = AVRational(num: 30, den: 1)
  result = toNonLinear(ptrInput, tb, mi, chunks)

proc readJson*(jsonStr: string, interner: var StringInterner,
    probes: Probes = nil): v3 {.raises: [AutoEditorError].} =
  let jsonNode = try: parseJson(jsonStr)
    except CatchableError as e: error "Invalid JSON: " & e.msg
  let version = jsonNode{"version"}.getStr("unknown")

  case version:
    of "3": return parseV3(jsonNode, interner)
    of "2": return parseV2(jsonNode, interner, probes)
    of "1": return parseV1(jsonNode, interner, probes)
    else: error &"Unsupported version: {version}"
