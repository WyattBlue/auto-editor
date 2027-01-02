import std/[algorithm, options, os, sequtils, sets, strformat, strutils, tables, terminal, times]
from std/math import round
import ./[action, av, edit, ffmpeg, license, log, media, stats, timeline]
import ./exports/[drops, edl, fcp11, fcp7, json, kdenlive, otio, shotcut]
import ./imports/[edl, fcp11, fcp7, json]
import ./lib/[clock, editutil, lang, paths]
import ./render/[format, subtitle]
import ./util/[bar, color, parse, rational, rules, timecode]
when not defined(emscripten):
  from std/browsers import openDefaultBrowser

proc freeActions*(args: EditOptions, tl: v3) =
  ## CLI actions are copied into the timeline, so release each shared buffer
  ## exactly once.
  var freed: HashSet[int]
  template freeOnce(a: Actions) =
    let address = int(a)
    if address > 1 and address notin freed:
      freed.incl address
      a.free()

  for a in tl.effects:
    freeOnce(a)
  freeOnce(args.whenInactive)
  freeOnce(args.whenActive)
  for item in args.labeledWhens:
    freeOnce(item.action)
  for item in args.setAction:
    freeOnce(item[0])


func prefixEquals(s, expected: string, stop: int): bool {.raises: [].} =
  if stop != expected.len:
    return false
  for i in 0 ..< stop:
    if s[i] != expected[i]:
      return false
  true

proc parseExportString*(exportStr: string): ExportSpec {.raises: [AutoEditorError].} =
  # Without this, `result` starts zeroed and the name's default is lost.
  result = ExportSpec()

  let colonPos = exportStr.find(':')
  let kindEnd = if colonPos == -1: exportStr.len else: colonPos
  result.kind =
    if exportStr.prefixEquals("", kindEnd): exAuto
    elif exportStr.prefixEquals("default", kindEnd): exDefault
    elif exportStr.prefixEquals("clip-sequence", kindEnd): exClipSequence
    elif exportStr.prefixEquals("v1", kindEnd): exV1
    elif exportStr.prefixEquals("v2", kindEnd): exV2
    elif exportStr.prefixEquals("v3", kindEnd): exV3
    elif exportStr.prefixEquals("premiere", kindEnd): exPremiere
    elif exportStr.prefixEquals("final-cut-pro", kindEnd): exFinalCutPro
    elif exportStr.prefixEquals("resolve", kindEnd): exResolve
    elif exportStr.prefixEquals("shotcut", kindEnd): exShotcut
    elif exportStr.prefixEquals("kdenlive", kindEnd): exKdenlive
    elif exportStr.prefixEquals("premiere-otio", kindEnd): exPremiereOtio
    elif exportStr.prefixEquals("edl", kindEnd): exEdl
    else: error &"Unknown export format: {exportStr[0 ..< kindEnd]}"

  if colonPos == -1:
    return

  let paramsStr = exportStr[colonPos+1..^1]

  var i = 0
  while i < paramsStr.len:
    while i < paramsStr.len and paramsStr[i] == ' ':
      inc i

    if i >= paramsStr.len:
      break

    let paramStart = i
    while i < paramsStr.len and paramsStr[i] notin {'=', ','}:
      inc i

    if i >= paramsStr.len or paramsStr[i] == ',':
      error &"--export: expected 'key=value', got '{paramsStr[paramStart ..< i]}'"

    let paramName = paramsStr[paramStart..i-1]
    inc i

    var value = ""
    if i < paramsStr.len and paramsStr[i] == '"':
      inc i
      while i < paramsStr.len:
        if paramsStr[i] == '\\' and i + 1 < paramsStr.len:
          # Handle escape sequences
          inc i
          case paramsStr[i]:
            of '"': value.add('"')
            of '\\': value.add('\\')
            else:
              value.add('\\')
              value.add(paramsStr[i])
        elif paramsStr[i] == '"':
          inc i
          break
        else:
          value.add(paramsStr[i])
        inc i
    else:
      # Unquoted value (until comma or end)
      while i < paramsStr.len and paramsStr[i] != ',':
        value.add(paramsStr[i])
        inc i

    case paramName:
      of "name": result.name = value
      of "version": discard  # Was valid, not anymore.
      else: error &"Unknown parameter: {paramName}"

    if i < paramsStr.len and paramsStr[i] == ',':
      inc i

proc normalizeRange(span: (TimeSpec, TimeSpec), tb: float64,
    arrayLen: int): (int, int) {.raises: [AutoEditorError].} =
  var start = toTb(span[0], tb)
  var stop = toTb(span[1], tb)
  if start < 0:
    start = max(0, arrayLen + start)
  if stop < 0:
    stop = max(0, arrayLen + stop)
  return (start, stop)

proc applyToRange(actionIndex: var seq[int], span: (TimeSpec, TimeSpec), tb: float64,
    value: int, maxLen: int) {.raises: [AutoEditorError].} =
  let len = if maxLen > 0: maxLen else: actionIndex.len
  let (start, stop) = normalizeRange(span, tb, len)
  if start >= stop:
    error &"Invalid range: start (frame {start}) must come before stop (frame {stop})"
  let cappedStop: int = min(stop, len)
  if cappedStop > actionIndex.len:
    actionIndex.setLen(cappedStop)
  for i in start ..< min(stop, actionIndex.len):
    actionIndex[i] = value

proc appendIndices(actionMap: var seq[Actions], extra: Actions, sIdx: int,
    made: var Table[(int, int), Actions]): seq[int] {.raises: [].} =
  let n = actionMap.len
  result = newSeq[int](n)
  for k in 0 ..< n:
    let base = actionMap[k]
    if base.isCut or extra.isEmpty:
      result[k] = k
    else:
      if (sIdx, k) notin made:
        try:
          made[(sIdx, k)] = newActions(toSeq(base.items) & toSeq(extra.items))
        except ActionParseError:
          made[(sIdx, k)] = base
      actionMap.add made.getOrDefault((sIdx, k))
      result[k] = actionMap.len - 1

proc remapRange(actionIndex: var seq[int], span: (TimeSpec, TimeSpec), tb: float64,
    remap: seq[int], maxLen: int) {.raises: [AutoEditorError].} =
  let len = if maxLen > 0: maxLen else: actionIndex.len
  let (start, stop) = normalizeRange(span, tb, len)
  if start >= stop:
    error &"Invalid range: start (frame {start}) must come before stop (frame {stop})"
  let cappedStop: int = min(stop, len)
  if cappedStop > actionIndex.len:
    actionIndex.setLen(cappedStop)
  for i in start ..< min(stop, actionIndex.len):
    actionIndex[i] = remap[actionIndex[i]]

func exportExt(ext: string, myExport: ExportKind, hasVideo: bool): string =
  ## The extension an export gets from `ext` (the one asked for, or the
  ## input's): a timeline format's own; for media, `ext`, or mp4 when that
  ## can't hold the video the export has (an audio-only input that gained a
  ## video layer).
  case myExport:
    of exPremiere: ".xml"
    of exFinalCutPro, exResolve: ".fcpxml"
    of exShotcut: ".mlt"
    of exKdenlive: ".kdenlive"
    of exPremiereOtio: ".otio"
    of exEdl: ".edl"
    of exV1: (if ext == ".json": ext else: ".v1")
    of exV2: ".v2"
    of exV3: ".v3"
    of exDefault:
      if hasVideo and not holdsVideo("x" & ext): ".mp4" else: ext
    else: ext

type OutputPlan* = object
  path*: string ## where to write
  kind*: ExportKind
  formatName*: string ## a name whose extension picks the container
  dropsVideo*: bool ## the named container can't hold the timeline's video

func planOutput*(userOut: string, `export`: ExportKind, path: string,
    isUrl, hasVideo, device: bool, intoDir = false): OutputPlan
    {.raises: [AutoEditorError].} =
  ## Where an export goes and as what, from `--output` (`userOut`), the
  ## input's `path`, and whether `userOut` is a `device` (or pipe), or a
  ## directory to put the default name in (`intoDir`).
  var dir, name, ext: string
  let unnamed = userOut == "" or userOut == "-" or intoDir
  let device = device and not unnamed
  if device:
    ext = agSplitFile(userOut).ext
  elif unnamed:
    if path == "":
      # When a timeline file is the input.
      if intoDir:
        error &"`--output` is a directory, name a file in it: {userOut}"
      error "`--output` must be set."
    (dir, name, ext) = agSplitFile(path)
    if intoDir:
      dir = userOut
    if isUrl:
      ext = "" # Don't inherit the downloaded file's container.
  else:
    (dir, name, ext) = agSplitFile(userOut)

  let root = dir / name

  if ext == "":
    # Use `mkv` as the default, because it can handle any encoder.
    ext = (if isUrl or path == "": ".mkv" else: agSplitFile(path).ext)

  var myExport = `export`
  if myExport == exAuto:
    case ext:
      of ".xml": myExport = exPremiere
      of ".fcpxml": myExport = exFinalCutPro
      of ".mlt": myExport = exShotcut
      of ".kdenlive": myExport = exKdenlive
      of ".otio": myExport = exPremiereOtio
      of ".edl": myExport = exEdl
      of ".json", ".v1": myExport = exV1
      of ".v2": myExport = exV2
      of ".v3": myExport = exV3
      else: myExport = exDefault
  result.kind = myExport

  # The default name copies the input's extension, so an audio-only input that
  # gained a video layer would silently lose it: exportExt prefers mp4. If the
  # user named the file, keep their choice and say what is being dropped.
  let fitted = exportExt(ext, myExport, hasVideo)
  if myExport == exDefault and fitted != ext and not unnamed and
      agSplitFile(userOut).ext != "":
    result.dropsVideo = true
  else:
    ext = fitted

  if userOut == "-":
    (result.path, result.formatName) = ("-", "-" & ext)
  elif device:
    # A device keeps its name; the format comes from what a file would be.
    (result.path, result.formatName) = (userOut, "x" & ext)
  else:
    result.path = (if unnamed: &"{root}_ALTERED{ext}" else: &"{root}{ext}")
    result.formatName = result.path

type DeviceMux* = object
  warning*: string # an option that had to be dropped, or ""
  fragment*: bool # the container must be fragmented to be readable

func deviceMux*(format: string, pipe, faststart, noFragmented: bool): DeviceMux
    {.raises: [AutoEditorError].} =
  ## How to mux `format` into a device, or a `pipe` if it is one. Faststart
  ## is always off: it reopens the finished file to read it back, which a
  ## device (even /dev/stdout redirected to a file) won't allow.
  if faststart:
    result.warning = "--faststart needs a regular file; writing without it"
  if pipe and format in ["mp4", "mov", "ipod", "3gp", "3g2", "psp", "f4v"]:
    if noFragmented:
      error &"{format} can't be written to a pipe without fragmenting; " &
        "drop --no-fragmented"
    result.fragment = true

proc setOutput(userOut: string, `export`: ExportKind, path: string,
    isUrl, hasVideo: bool): OutputPlan {.raises: [AutoEditorError].} =
  # Splitting a directory as if it were a file would write beside it.
  let intoDir = userOut != "" and userOut != "-" and
    (userOut[^1] in {'/', '\\'} or dirExists(userOut))
  result = planOutput(userOut, `export`, path, isUrl, hasVideo,
    device = isDevicePath(userOut), intoDir = intoDir)
  if result.dropsVideo:
    warning &"{agSplitFile(userOut).ext} can't hold a video stream; it will be dropped"

proc defaultOutput*(input: string, `export`: ExportKind, hasVideo: bool): string =
  ## Where an export of `input` goes when no output is asked for.
  planOutput("", `export`, input, isUrl = false, hasVideo = hasVideo,
    device = false).path

proc setVideoCodec(inCodec: string, src: MediaInfo, rule: Rules,
    isUrl = false): string {.raises: [].} =
  if inCodec != "auto":
    return inCodec

  let codecId =
    if isUrl or src.v.len == 0: ID_H264 else: src.v[0].codecId

  if rule.defaultVid == ID_NONE or rule.allowsCodec(codecId):
    return $avcodec_get_name(codecId)
  return $avcodec_get_name(rule.defaultVid)

proc applyAdds(tl: var v3, args: var EditOptions,
    interner: var StringInterner, probes: Probes, mixAudio: var bool) {.raises: [AutoEditorError].} =
  ## Inject `add:` overlays as new layers. Each spec overlays its source on
  ## every base-layer (v[0]) clip whose section matches the spec's selector
  ## (0 = silent, 1 = normal), spanning the same timeline range. With
  ## `follow-base` (default), the overlay mirrors the base clip's source offset,
  ## so it follows the base layer's cuts and stays time-synced like a second
  ## camera angle (matching the app); with `follow-base=0` it restarts from frame
  ## 0 each section (logo/gif use). Placement (when given) is carried by a `pos`
  ## action in the overlay clip's effects group.
  ##
  ## An `add:` contributes every stream its source holds: a file with picture and
  ## sound becomes a video layer plus one audio layer per audio stream (mirroring
  ## the same sections, so the two stay in sync), an audio-only file or an audio
  ## generator (`add:tone`) becomes audio layers alone, and a still image or a
  ## video generator becomes a video layer alone.
  if args.adds.len == 0:
    return

  func isAudioGen(spec: AddSpec): bool =
    spec.generator.len > 0 and spec.generator.split(':')[0] in audioGeneratorActions

  # Probe each source up front: what it holds decides which layers it gets, and
  # a soundless spec must not drag in a video canvas it does not need.
  var mis = newSeq[MediaInfo](args.adds.len)
  var soundOnly = newSeq[bool](args.adds.len)
  for i, spec in args.adds:
    if spec.generator.len > 0:
      soundOnly[i] = isAudioGen(spec)
    else:
      mis[i] = probes.probe(spec.path)
      soundOnly[i] = mis[i].v.len == 0

  # Audio-only timeline: synthesize a background base video track so the
  # overlays have a canvas — but only if some kept section matches an add's
  # selector. With no "active" portion (e.g. `--edit all` + `-w:1 add`), there
  # is nothing to draw on, so no video stream is produced.
  if tl.v.len == 0 and soundOnly.anyIt(not it):
    if tl.a.len == 0:
      return
    var matches = false
    for i, spec in args.adds:
      # Sound-only specs have no picture, so they can't match here.
      if not soundOnly[i]:
        for clip in tl.a[0]:
          if clip.effects.int == spec.selector:
            matches = true
            break
      if matches: break
    if not matches:
      return
    var base: seq[Clip]
    for clip in tl.a[0]:
      base.add Clip(src: nil, start: clip.start, dur: clip.dur,
        offset: clip.offset, effects: clip.effects, stream: 0)
    tl.langs.insert(toLang("und"), 0) # video lang precedes audio langs
    tl.v.add base

  # Every spec mirrors the same base sections. Snapshot the layer: the loop
  # appends to both v and a, and a[0] would otherwise start naming an added one.
  let refLayer = (if tl.v.len > 0: tl.v[0]
                  elif tl.a.len > 0: tl.a[0]
                  else: newSeq[Clip]())

  var effectIndex: EffectIndex
  for i, spec in args.adds:
    let audioGen = isAudioGen(spec)
    if audioGen and spec.hasPos:
      error "add: " & spec.generator.split(':')[0] & " is audio, it cannot be placed"
    # A generator layer has no source; the renderer gives it a clear canvas.
    let srcPtr = (if spec.generator.len > 0: nil else: interner.intern(spec.path))
    # The overlay's effects group: an optional `pos` placement action followed by
    # any actions chained after `add:` (which apply to this layer, not the base).
    var acts: seq[Action]
    if spec.hasPos:
      acts.add Action(kind: actPos, pxKf: spec.xKf, pyKf: spec.yKf,
        pscaleKf: spec.scaleKf)
    var group = aNil
    try:
      if spec.generator.len > 0:
        # First, so the chained actions operate on what it drew.
        acts.add parseAction(spec.generator)
      if spec.effects.len > 0:
        block:
          let parsed = parseActions(spec.effects)
          defer: parsed.free()
          for a in parsed:
            acts.add a
      if acts.len > 0:
        group = newActions(acts)
    except ActionParseError as e:
      error e.msg
    let eIdx = effectIndex.intern(tl.effects, group)
    var track: seq[Clip]
    # A generator has no source timeline, so `offset` (and `follow-base` with it)
    # is meaningless for one: it renders from its position on the timeline.
    let follows = spec.followBase and spec.generator.len == 0
    for clip in refLayer:
      if clip.effects.int == spec.selector:
        track.add Clip(src: srcPtr, start: clip.start, dur: clip.dur,
          offset: (if follows: clip.offset else: 0), effects: eIdx, stream: 0)
    if track.len != 0:
      if not soundOnly[i]:
        tl.langs.insert(toLang("und"), tl.v.len) # keep video langs before audio
        tl.v.add track

      # An added layer is an overlay, so its sound has to be heard over the base
      # rather than written beside it as a second stream (which .wav/.mp3 can't
      # hold). Audio langs come last, so append.
      if audioGen:
        tl.langs.add toLang("und")
        tl.a.add track
        mixAudio = true
      else:
        # The overlay's own audio, one layer per stream, on the same sections as
        # its picture so the two stay in sync.
        for stream in 0 ..< mis[i].a.len:
          var atrack = track
          for clip in atrack.mitems:
            clip.stream = int16(stream)
          tl.langs.add mis[i].a[stream].lang
          tl.a.add atrack
          mixAudio = true
  tl.updateNumberOfSrc()

proc applyLayers(tl: var v3, args: var EditOptions, interner: var StringInterner,
    probes: Probes, mixAudio: var bool) =
  ## Composite `args.layers` over the edit as the desktop app's
  ## buildOverlayJson does: the last layer lowest, the first on top, each
  ## clamped to [start, finish) of the output.
  if args.layers.len == 0 or (tl.v.len == 0 and tl.a.len == 0):
    return
  let base = (if tl.v.len > 0: tl.v[0] else: tl.a[0])
  var total = 0'i64
  for clip in base: total = max(total, clip.start + clip.dur)

  var effectIndex: EffectIndex
  proc group(tl: var v3, index: var EffectIndex, actions: seq[Action]): uint32 =
    index.intern(tl.effects, newActions(actions))

  for li in countdown(args.layers.high, 0):
    let spec = args.layers[li]
    let first = clamp(spec.start, 0, total)
    let last = clamp((if spec.finish < 0: total else: spec.finish), first, total)
    if last > first:
      var own: seq[Action]
      if spec.effects.len > 0:
        try:
          let parsed = parseActions(spec.effects)
          defer: parsed.free()
          for a in parsed: own.add a
        except ActionParseError as e:
          error e.msg
      let src = interner.intern(spec.path)
      let mi = probes.probe(spec.path)
      var track: seq[Clip]
      if spec.followCuts and not mi.isStill:
        # The base's sections, speeds included, so the layer stays in step
        # with the source it's laid over.
        var groups: Table[uint32, uint32]
        for clip in base:
          let a = max(clip.start, first)
          let b = min(clip.start + clip.dur, last)
          if b > a:
            # Offsets are in speed-scaled frames, so a trim of k output frames
            # moves the offset by k; a speed ramp is cut down with the clip.
            var part = tl.sliceClip(effectIndex, clip, a, b)
            if part.effects notin groups:
              var acts: seq[Action]
              for x in tl.effects[part.effects]: acts.add x
              acts.add own
              groups[part.effects] = tl.group(effectIndex, acts)
            part.src = src
            part.stream = 0
            part.effects = groups[part.effects]
            track.add part
      else:
        track.add Clip(src: src, start: first, dur: last - first, offset: first,
          effects: tl.group(effectIndex, own))

      if mi.v.len > 0:
        tl.langs.insert(toLang("und"), tl.v.len) # keep video langs before audio
        tl.v.add track
      # Its sound is heard over the base, like an `add:` layer's.
      for stream in 0 ..< mi.a.len:
        var atrack = track
        for clip in atrack.mitems: clip.stream = int16(stream)
        tl.langs.add mi.a[stream].lang
        tl.a.add atrack
        mixAudio = true
  tl.updateNumberOfSrc()

type BuiltTimeline* = object
  tl*: v3
  usePath*: string ## the media input to name outputs after, if any
  mi*: MediaInfo
  lengths*: MediaLengths ## of the inputs whose length the edit had to find
  media*: seq[string] ## the inputs read as media, in order; none if the timeline was imported
  mixAudio*: bool ## an overlay's sound has to be mixed into the base's to be heard

proc buildTimeline*(args: var EditOptions, audio: AudioSettings,
    interner: var StringInterner, bar: Bar, probes: Probes = nil,
    keepOpen = true): BuiltTimeline =
  ## Analyze the inputs and decide every cut without exporting anything.
  ## Release with `freeActions(args, result.tl)` when done. `probes` keeps
  ## what each file was probed for, and the file open too unless `keepOpen`
  ## is off: one job can have more inputs than a process may hold open.
  var tlV3: v3
  var usePath = ""
  var mi: MediaInfo
  var lengths = (if probes != nil: probes.lengths else: default(MediaLengths))
  var media: seq[string]
  var markersPlaced = false
  var mixAudio = false
  if args.inputs.len == 0 and not stdin.isatty():
    let stdinContent = readAll(stdin)
    tlV3 = readJson(stdinContent, interner, probes)
    tlV3.applyArgs(args, audio)
  else:
    if args.inputs.len == 0:
      error "You need to give auto-editor an input file."
    let input = args.inputs[0]
    let inputExt = agSplitFile(input).ext

    if inputExt in [".v1", ".v2", ".v3", ".json"]:
      let text = (try: readFile(input) except IOError: error "Cannot read: " & input)
      tlV3 = readJson(text, interner, probes)
      tlV3.applyArgs(args, audio)
    elif inputExt == ".xml":
      tlV3 = fcp7ReadXml(input, interner)
      tlV3.applyArgs(args, audio)
      usePath = input
    elif inputExt == ".edl":
      tlV3 = edlRead(input, interner, args.timebase, probes)
      tlV3.applyArgs(args, audio)
      usePath = input
    elif inputExt in [".fcpxml", ".fcpxmld"]:
      tlV3 = fcp11ReadXml(input, interner)
      tlV3.applyArgs(args, audio)
      # A bundle names its output as the .fcpxml it holds.
      usePath = input.changeFileExt(".fcpxml")
    else:
      usePath = input
      media = args.inputs
      var tb = AVRational(num: 30, den: 1)
      if args.timebase != AVRational(num: 0, den: 0):
        tb = args.timebase

      let bg = args.background.get(RGBColor(red: 0, green: 0, blue: 0))
      var tlInitialized = false
      var concatOffset = 0 # where this input starts, inputs laid end to end
      var appended: Table[(int, int), Actions]

      for i in 0 ..< args.inputs.len:
        let fresh = probes == nil or not probes.holds(args.inputs[i])
        let container =
          if probes != nil: probes.container(args.inputs[i])
          else: (try: av.open(args.inputs[i]) except IOError as e: error e.msg)
        defer:
          if probes == nil: container.close()
          elif not keepOpen: probes.release(args.inputs[i])

        if i == 0 and args.timebase == AVRational(num: 0, den: 0):
          if container.video.len > 0:
            let avgFr = container.video[0].avg_frame_rate
            if avgFr.isValid:
              tb = makeSaneTimebase(avgFr)

        var labels = interpretEdit(args, container, args.inputs[i], tb, bar,
          lengths, fresh)
        let tbf = tb.float64
        let startMargin = toTb(args.margin[0], tbf)
        let endMargin = toTb(args.margin[1], tbf)
        let mincut = toTb(args.smooth[0], tbf)
        let minclip = toTb(args.smooth[1], tbf)

        # Margin and smoothing act on the binary keep/cut boundary (active = any
        # non-silent label). Run them on that mask, then fold the result back into the
        # labels: where margin/mincut turned silence active, call it label 1 (normal);
        # where minclip cut a short active clip, set it silent (0). Labels 0/1 alone
        # round-trip through this mask unchanged.
        var active = newSeq[bool](labels.len)
        for i in 0 ..< labels.len:
          active[i] = labels[i] != 0'u8

        let sound = active
        mutMargin(active, startMargin, endMargin)
        smoothing(active, mincut, minclip)

        # These go after smoothing so they land on a clip that survives it, not on
        # a blip minclip removes.
        if args.introMargin.isSome:
          mutIntroMargin(active, sound, toTb(args.introMargin.get, tbf))
        if args.outroMargin.isSome:
          mutOutroMargin(active, sound, toTb(args.outroMargin.get, tbf))

        for i in 0 ..< labels.len:
          if not active[i]:
            labels[i] = 0'u8
          elif labels[i] == 0'u8:
            labels[i] = 1'u8

        # actionMap is indexed by label: 0 = silent, 1 = normal, >= 2 come from
        # --when:N (defaulting to aNil = keep). --set-action ranges append unique
        # indices beyond maxLabel below, so they never collide with a label.
        var maxLabel = 1
        for le in args.labeledEdits:
          maxLabel = max(maxLabel, le.label)
        for lw in args.labeledWhens:
          maxLabel = max(maxLabel, lw.label)
        var actionMap = newSeq[Actions](maxLabel + 1)
        actionMap[0] = args.whenInactive
        actionMap[1] = args.whenActive
        for lw in args.labeledWhens:
          actionMap[lw.label] = lw.action
        var actionIndex: seq[int] = labels.map(proc(x: uint8): int = int(x))

        template conLen(): int =
          int(round((lengths.mediaLength(container, args.inputs[i]) * tb).float64))

        for sIdx in 0 ..< args.setAction.len:
          let actionRange = args.setAction[sIdx]
          let span = (actionRange[1], actionRange[2])
          if actionRange.append:
            let remap = appendIndices(actionMap, actionRange[0], sIdx, appended)
            if args.setActionConcat:
              let lo = max(toTb(span[0], tbf) - concatOffset, 0)
              let hi = min(toTb(span[1], tbf) - concatOffset, labels.len)
              if hi > lo:
                remapRange(actionIndex, (frames(lo), frames(hi)), tbf, remap, conLen)
            else:
              remapRange(actionIndex, span, tbf, remap, conLen)
          else:
            # A set-action range is an explicit override, conceptually distinct
            # from the `-w:0`/`-w:1` (silent/normal) sections. Give it a unique
            # effects index (never deduping into indices 0/1) so an `add` selector
            # matches only what it should: `-w:1 add` overlays genuine active
            # sections, not a `--set-action`/`--add-in` range, and a set-action's
            # own `add` matches just that range.
            actionMap.add actionRange[0]
            let aIdx = actionMap.len - 1
            if args.setActionConcat:
              # An editor's range, over the inputs end to end: only its part on
              # this input applies, in this input's frames.
              let lo = max(toTb(span[0], tbf) - concatOffset, 0)
              let hi = min(toTb(span[1], tbf) - concatOffset, labels.len)
              if hi > lo:
                applyToRange(actionIndex, (frames(lo), frames(hi)), tbf, aIdx, conLen)
            else:
              applyToRange(actionIndex, span, tbf, aIdx, conLen)
            if i == 0:
              for a in args.adds.mitems:
                if a.setActionRef == sIdx:
                  a.selector = aIdx

        let inputMi =
          if probes != nil: probes.probe(args.inputs[i])
          else: initMediaInfo(container.formatContext, args.inputs[i])

        if not tlInitialized:
          mi = inputMi
          tlV3 = initLinearTimeline(interner.intern(args.inputs[i]), tb, bg, mi,
              actionMap, actionIndex)
          tlInitialized = true
        else:
          appendLinearTimeline(tlV3, interner.intern(args.inputs[i]), inputMi,
            actionIndex)
        # As an editor's plan lays the inputs out (planEdit): by their analysis.
        concatOffset += labels.len

      tlV3.mapMarkers(args.markers)
      markersPlaced = true
      applyAdds(tlV3, args, interner, probes, mixAudio)
      applyLayers(tlV3, args, interner, probes, mixAudio)
      tlV3.applyArgs(args, audio)
      if args.transition.sign > 0:
        tlV3.addTransitions(args.transitionKind,
          toTb(args.transition, tlV3.tb.float).int64,
          toTb(args.transitionMinCut, tlV3.tb.float).int64)
      elif args.placedTransitions.len > 0:
        tlV3.placeTransitions(args.placedTransitions)

  if args.markers.len > 0 and not markersPlaced:
    warning "Markers in source time only apply to media inputs; left out"
  if probes != nil: probes.lengths = lengths
  BuiltTimeline(tl: tlV3, usePath: usePath, mi: mi, lengths: lengths,
    media: media, mixAudio: mixAudio)

type EditPlan* = object
  tb*: AVRational
  chunks*: seq[tuple[start, stop: int64, speed: float64, actions: seq[string]]]
    ## Frames at `tb`, the inputs' frames laid end to end; speed 99999 is a
    ## cut. `actions` is the section's chain as auto-editor writes it, e.g.
    ## @["speed:2.0", "volume:0.5"], @["cut"], or empty to leave it as is.
  sourceFrames*: seq[int64] ## each input's length, in that order
  markers*: seq[Marker]

proc planEdit*(args: var EditOptions): EditPlan =
  ## Decide every cut without rendering anything. Layers and placed
  ## transitions are dropped from `args`: they'd make the edit more than a
  ## list of cuts. Frees `args`' actions, as `editMedia` does.
  args.layers = @[]
  args.placedTransitions = @[]
  var interner: StringInterner
  defer: interner.cleanup()
  let built = buildTimeline(args, AudioSettings(), interner,
    initBar(BarType.none))
  defer: freeActions(args, built.tl)
  if not built.tl.isLinear:
    error "This edit can't be shown as a simple list of cuts"
  result = EditPlan(tb: built.tl.tb, markers: built.tl.markers)
  # Each input's chunks count from its own frame 0; lay them end to end so
  # the inputs share one frame space.
  var offset, prevEnd = 0'i64
  for clip in built.tl.clips2:
    let (start, stop) = (clip.start, clip.`end`)
    if start == 0 and prevEnd > 0:
      result.sourceFrames.add prevEnd
      offset += prevEnd
    # The speed as v1Chunks reckons it, beside the whole chain.
    let group = built.tl.effects[clip.effect]
    var speed = 1.0
    var actions: seq[string]
    if group.isCut:
      speed = 99999.0
      actions = @["cut"]
    else:
      for a in group:
        if a.kind == actSpeed: speed *= a.val.float64
        actions.add a.texts
    result.chunks.add (start + offset, stop + offset, speed, actions)
    prevEnd = stop
  if prevEnd > 0: result.sourceFrames.add prevEnd
type TimelineExport* = range[exV1 .. exEdl]
  ## The exports that write a timeline for an editor, or as JSON, not media.

proc overInput(inputs: seq[string], tl: v3, path: string): bool =
  ## Whether `path` is a file the edit reads.
  for input in inputs:
    if isSameFile(input, path):
      return true
  for src in tl.uniqueSources:
    if isSameFile(src[], path):
      return true
  false

proc requireTimelineLicense(licenseKey: string, tl: v3) =
  # Timeline/project exports that draw from more than one source remain a paid
  # feature. Rendered media is handled in makeMedia, where an unlicensed render
  # can continue at SD resolution. This also covers timelines imported from a
  # file/stdin, which never pass through the CLI-level checks.
  if tl.numberOfSrc > 1:
    requireLicense(licenseKey, "export a timeline with multiple sources",
      "cli-multi-src")

proc writeTimeline(tl: var v3, interner: var StringInterner, probes: Probes,
    kind: TimelineExport, output, name: string) =
  ## `tl` is changed into what `kind` can hold: a caller that goes on using
  ## its timeline gives a clone.
  warnDrops(tl, kind)
  if kind.isEditorExport:
    tl.silenceHolds()

  case kind:
  of exV1, exV2, exV3:
    exportJsonTl(tl, kind, output)
  of exPremiere:
    fcp7WriteXml(name, output, tl, probes)
  of exFinalCutPro:
    fcp11WriteXml(name, output, tl, probes, resolve = false)
  of exResolve:
    tl.setStreamTo0(interner)
    fcp11WriteXml(name, output, tl, probes, resolve = true)
  of exShotcut:
    shotcutWriteMlt(output, tl)
  of exKdenlive:
    kdenliveWrite(output, tl, probes)
  of exPremiereOtio:
    otioWrite(name, output, tl, probes)
  of exEdl:
    edlWrite(name, output, tl)

type DeviceAsk = tuple[faststart, noFragmented, isUrl: bool]
  ## What only a command line says: the flags given by name, which a device
  ## can't always honor, and whether the input was downloaded.

proc renderMedia(edit: EditOptions, render: RenderOptions, tl: var v3,
    probes: Probes, mi: MediaInfo, plan: OutputPlan, namedOutput: bool,
    inputVideo: sink VideoSettings, audio: AudioSettings, bar: Bar,
    ask: DeviceAsk = (false, false, false)): bool =
  ## Render `tl` as `plan` has it, a clip sequence included, with the
  ## inputs' subtitle sidecars retimed beside it. `namedOutput` is whether
  ## the output's name was asked for. Returns whether it went to a device.
  var opts = render
  let (output, formatName) = (plan.path, plan.formatName)
  if output == "-":
    error "Exporting media files to stdout is not supported."

  let rule = initRules(formatName)
  let device = isDevicePath(output)
  if device:
    let mux = deviceMux($rule.format.name, isPipePath(output), ask.faststart,
      ask.noFragmented)
    if mux.warning != "":
      warning mux.warning
    if mux.fragment:
      opts.mux = muxFragmented
    elif opts.mux == muxFaststart:
      opts.mux = muxPlain
  var video = inputVideo
  video.codec = setVideoCodec(video.codec, mi, rule, ask.isUrl)
  let cache = newMediaCache()
  defer: cache.close()

  if plan.kind == exClipSequence:
    if device:
      error "clip-sequence export writes several files; --output must be a file path"
    if not tl.isLinear:
      error "Timeline too complex to use clip-sequence export"

    func appendFilename(path, val: string): string =
      let (dir, name, ext) = agSplitFile(path)
      return (dir / name) & val & ext

    var clips2: seq[Clip2] = @[]
    for clip in tl.clips2:
      if not tl.effects[clip.effect].isCut:
        clips2.add(clip)

    let unique = tl.uniqueSources()
    if unique.len > 1:
      error "clip-sequence export only supports one input source"
    var src: ptr string
    for u in unique:
      src = u
      break
    if src == nil:
      error "Trying to render an empty timeline"

    let mi = probes.probe(src[])

    # Every name is checked before any clip is written: an input replaced
    # midway would leave the sequence half made.
    var clipPaths: seq[string]
    for clipNum in 0 ..< clips2.len:
      clipPaths.add appendFilename(output, &"-{clipNum}")
      if overInput(edit.inputs, tl, clipPaths[^1]):
        error &"The output would overwrite an input: {clipPaths[^1]}"

    for clipNum, clip2 in clips2.pairs:
      var myTimeline = toNonLinear2(src, tl.tb, mi, @[clip2], tl.effects)
      applyArgs(myTimeline, edit, audio)
      makeMedia(edit, opts, video, audio, myTimeline, clipPaths[clipNum], rule, bar,
        cache)
  else:
    makeMedia(edit, opts, video, audio, tl, output, rule, bar, cache)

  # Retiming embedded subtitles is handled by makeMedia. Also retime every
  # subtitle-only sibling of each original media input into its own sidecar,
  # named after the output, which a device has no room for.
  if device:
    return true
  for input in edit.inputs:
    let (inputDir, inputName, _) = agSplitFile(input)
    var inputLayer: seq[Clip]
    let baseLayer =
      if tl.v.len > 0: tl.v[0]
      elif tl.a.len > 0: tl.a[0]
      else: @[]
    for clip in baseLayer:
      if clip.src != nil and clip.src[] == input:
        inputLayer.add clip

    if inputLayer.len != 0:
      var siblings: seq[string]
      for kind, name in walkDir(if inputDir == "": "." else: inputDir, relative = true):
        if kind in {pcFile, pcLinkToFile} and name.startsWith(inputName & "."):
          siblings.add inputDir / name
      siblings.sort()
      for sibling in siblings:
        if sibling != input:
          var sidecar: InputContainer
          try:
            sidecar = av.open(sibling)
          except IOError:
            continue
          let isSubtitleOnly = sidecar.subtitle.len > 0 and
            sidecar.video.len == 0 and sidecar.audio.len == 0
          sidecar.close()
          if isSubtitleOnly:
            let (subDir, subName, subExt) = agSplitFile(sibling)
            var altered = (subDir / subName) & "_ALTERED" & subExt
            if namedOutput:
              let (outDir, outName, _) = agSplitFile(output)
              altered =
                if edit.inputs.len == 1: (outDir / outName) & subName[inputName.len .. ^1] & subExt
                else: (outDir / subName) & "_ALTERED" & subExt
              # Named after the output, it can land on the source's own
              # sidecar, or on another one (`-o video.fr.mp4` beside
              # video.srt and video.fr.srt).
              if siblings.anyIt(isSameFile(it, altered)):
                altered = (subDir / subName) & "_ALTERED" & subExt
            if overInput(edit.inputs, tl, altered):
              error &"The subtitle would overwrite an input: {altered}"
            makeAlteredSubtitle(sibling, altered, inputLayer, tl.effects, tl.tb)
  false

proc editMedia*(args: var mainArgs, inputVideo: sink VideoSettings,
    audio: AudioSettings,
    startTime: float = log.start) =
  av_log_set_level(AV_LOG_QUIET)

  var tl: v3
  var interner: StringInterner
  defer: interner.cleanup()
  defer: freeActions(args, tl)

  if args.progress == machine and args.output != "-":
    conwrite "Starting"

  let bar = initBar(args.progress)
  defer: bar.destroy()

  let probes = newProbes()
  defer: probes.close()

  let built = buildTimeline(args, audio, interner, bar, probes, keepOpen = false)
  tl = built.tl

  # Before the output is planned: stats write none, so need no name for one.
  if args.preview:
    preview(tl, built.media, built.lengths)
    return

  var render = args.renderOptions
  render.mixAudioStreams = render.mixAudioStreams or built.mixAudio
  let hasVideo = tl.v.len > 0 and not render.removeVideo
  let plan = setOutput(args.output, args.`export`.kind, built.usePath,
    args.urlInput, hasVideo)

  # Writing over a file while it's still being read loses it.
  if plan.path != "-" and overInput(args.inputs, tl, plan.path):
    error &"The output would overwrite an input: {plan.path}"

  var device = false
  case plan.kind
  of exAuto:
    error "Internal error: unresolved automatic export format"
  of exDefault, exClipSequence:
    # A device warns of its own that it can't take faststart.
    if render.mux == muxFragmented and args.faststart and
        not isDevicePath(plan.path):
      warning "Fragmented is enabled, will not apply faststart."
    device = renderMedia(args, render, tl, probes, built.mi, plan,
      args.output != "", inputVideo, audio, bar,
      (args.faststart, args.noFragmented, args.urlInput))
  else:
    requireTimelineLicense(args.licenseKey, tl)
    if inputVideo.vfr or inputVideo.frameRate.isValid:
      warning "--frame-rate only sets a rendered video's rate; " &
        "--time-base sets a timeline's"
    writeTimeline(tl, interner, probes, plan.kind, plan.path, args.`export`.name)
    return

  bar.destroy()

  let seconds = round(epochTime() - startTime, 2)
  notice &"Finished. took {seconds} seconds ({toTimecode(seconds, display)})"

  when not defined(emscripten):
    if args.open and not (args.noOpen or device):
      openDefaultBrowser(plan.path)

type Edit* = ref object
  ## The edit of some inputs, decided once and exported as often as wanted.
  ## `close` it when done.
  opts: EditOptions
  tl: v3
  interner: StringInterner
  probes: Probes
  usePath: string
  mi: MediaInfo
  mixAudio: bool
  closed: bool

proc close*(e: Edit) =
  if e.closed: return
  e.closed = true
  e.probes.close()
  freeActions(e.opts, e.tl)
  e.interner.cleanup()
  reset(e.tl)

func timeline*(e: Edit): lent v3 = e.tl

proc makeEdit*(options: sink EditOptions): Edit =
  ## Analyze the inputs and decide every cut. Owns `options`: its actions
  ## are freed on `close`.
  if options.inputs.len == 0:
    error "An edit needs an input file"
  av_log_set_level(AV_LOG_QUIET)
  result = Edit(opts: options, probes: newProbes())
  # A job's hooks make their own bar of this one.
  let bar = initBar(BarType.none)
  defer: bar.destroy()
  try:
    var built = buildTimeline(result.opts, AudioSettings(), result.interner,
      bar, result.probes, keepOpen = false)
    result.tl = move(built.tl)
    result.usePath = built.usePath
    result.mi = built.mi
    result.mixAudio = built.mixAudio
  except CatchableError:
    result.close()
    raise

proc makeEdit*(inputs: openArray[string],
    expr: sink EditExpr = edit(audioMethod())): Edit =
  ## Keep the frames of `inputs` that `expr` marks, with every other option
  ## at its default.
  makeEdit(EditOptions(inputs: @inputs, edit: expr))

proc makeEdit*(inputs: openArray[string], m: EditMethod): Edit =
  makeEdit(inputs, edit(m))

proc planFor(e: Edit, output: string, kind: ExportKind, hasVideo: bool): OutputPlan =
  if e.closed:
    error "The edit is closed"
  result = setOutput(output, kind, e.usePath, isUrl = false, hasVideo = hasVideo)
  if result.path != "-" and overInput(e.opts.inputs, e.tl, result.path):
    error &"The output would overwrite an input: {result.path}"

proc write*(e: Edit, format: TimelineExport, output = "",
    name = "Auto-Editor Media Group"): string {.discardable.} =
  ## Write the edit as a timeline called `name`, and return where: `output`,
  ## or with none, beside the first input.
  let plan = e.planFor(output, format, e.tl.v.len > 0)
  requireTimelineLicense(e.opts.licenseKey, e.tl)
  var tl = e.tl.clone()
  writeTimeline(tl, e.interner, e.probes, format, plan.path, name)
  plan.path

proc render*(e: Edit, output = "", video: sink VideoSettings = VideoSettings(),
    audio = AudioSettings(), options = RenderOptions()): string {.discardable.} =
  ## Render the edit as media, and return where: `output`, or with none,
  ## beside the first input.
  let plan = e.planFor(output, exDefault,
    e.tl.v.len > 0 and not options.removeVideo)
  var tl = e.tl.clone()
  if audio.layout != "":
    tl.layout = initLayout(audio.layout)
  var opts = options
  opts.mixAudioStreams = opts.mixAudioStreams or e.mixAudio
  let bar = initBar(BarType.none)
  defer: bar.destroy()
  discard renderMedia(e.opts, opts, tl, e.probes, e.mi, plan, output != "",
    video, audio, bar)
  plan.path
