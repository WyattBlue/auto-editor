import std/[json, sequtils]
import ../[action, ffmpeg, log, timeline]
import ../lib/[lang, paths]
import ../util/color

func effectGroupStrs(actions: Actions): seq[string] {.raises: [].} =
  if actions.isCut: return @["cut"]
  for a in actions: result.add a.texts

func effectGroupToJson(actions: Actions): JsonNode {.raises: [].} =
  %effectGroupStrs(actions)

type GroupStrs = seq[tuple[made: bool, strs: seq[string]]]
  ## Each of a timeline's effect groups as written, once it has been asked
  ## for. Clips share a few groups, and writing an action out costs far more
  ## than making its JSON node from the text.

func tracksToJson(tracks: seq[seq[Clip]], effects: seq[Actions],
    written: var GroupStrs): JsonNode {.raises: [].} =
  written.setLen(effects.len)
  result = newJArray()
  for track in tracks:
    var trackArray = newJArray()
    for clip in track:
      var clipObj = newJObject()
      # A synthesized base clip (audio-only timeline that gained overlays)
      # has no media; null keeps it importable.
      clipObj["src"] = (if clip.src != nil: %clip.src[] else: newJNull())
      clipObj["start"] = %clip.start
      clipObj["dur"] = %clip.dur
      clipObj["offset"] = %clip.offset
      clipObj["stream"] = %clip.stream
      let effectGroup = effects[clip.effects]
      if not effectGroup.isEmpty:
        if not written[clip.effects].made:
          written[clip.effects] = (true, effectGroupStrs(effectGroup))
        clipObj["effects"] = %written[clip.effects].strs
      trackArray.add(clipObj)
    result.add(trackArray)

func captionsToJson(tracks: seq[CaptionTrack]): JsonNode {.raises: [].} =
  result = newJArray()
  for track in tracks:
    var cues = newJArray()
    for cue in track.cues:
      cues.add %*{"start": cue.start, "dur": cue.dur, "text": cue.text}
    result.add %*{"lang": $track.lang, "cues": cues}

func markersToJson(markers: seq[Marker]): JsonNode {.raises: [].} =
  result = newJArray()
  for m in markers:
    result.add %*{"start": m.start, "dur": m.dur, "name": m.name,
      "color": $m.color, "note": m.note}

func transitionsToJson(tracks: seq[seq[Transition]]): JsonNode {.raises: [].} =
  result = newJArray()
  for track in tracks:
    var arr = newJArray()
    for t in track:
      var node = %*{
        "kind": $t.kind,
        "at": t.at,
        "dur": t.dur,
        "alignment": (case t.alignment
        of taStart: "start"
        of taCenter: "center"
        of taEnd: "end")
      }
      if t.easeIn != defaultEase: node["easeIn"] = %t.easeIn
      if t.easeOut != defaultEase: node["easeOut"] = %t.easeOut
      arr.add node
    result.add arr

func `%`(self: v1): JsonNode {.raises: [].} =
  let jsonChunks = self.chunks.mapIt(%[%it[0], %it[1], %it[2]])
  return %* {
    "version": "1",
    "source": self.source,
    "timebase": $self.tb.num & "/" & $self.tb.den,
    "chunks": jsonChunks,
  }

func `%`(self: v2): JsonNode {.raises: [].} =
  let jsonClips = self.clips.mapIt(%[%it.start, %it.`end`, %it.`effect`])
  let jsonEffects = self.effects.mapIt(effectGroupToJson(it))
  return %* {
    "version": "2",
    "source": self.source,
    "tb": $self.tb.num & "/" & $self.tb.den,
    "effects": jsonEffects,
    "clips": jsonClips,
  }

func `%`*(self: v3): JsonNode {.raises: [].} =
  var written: GroupStrs
  result = %* {
    "version": "3",
    "templateFile": (if self.templateFile != nil: self.templateFile[] else: ""),
    "timebase": $self.tb.num & "/" & $self.tb.den,
    "background": self.bg.toString,
    "resolution": [self.res[0], self.res[1]],
    "samplerate": self.sr,
    "layout": $(self.layout),
    "langs": self.langs,
    "c": captionsToJson(self.c),
    "v": tracksToJson(self.v, self.effects, written),
    "a": tracksToJson(self.a, self.effects, written),
    "sidecar": tracksToJson(self.s, self.effects, written),
  }
  if self.markers.len > 0:
    result["markers"] = markersToJson(self.markers)
  if self.vt.len > 0 or self.at.len > 0:
    result["transitions"] = %*{
      "v": transitionsToJson(self.vt),
      "a": transitionsToJson(self.at)
    }

proc v1Chunks*(tlV3: v3): seq[(int64, int64, float64)] =
  ## (start, end, speed) per clip; speed 99999 marks a cut.
  for clip2 in tlV3.clips2:
    var speed = 1.0
    let effectGroup = tlV3.effects[clip2.effect]
    if effectGroup.isCut:
      speed = 99999.0
    else:
      for effect in effectGroup:
        if effect.kind == actSpeed:
          speed *= effect.val.float64
    result.add (clip2.start, clip2.`end`, speed)

proc exportJsonTl*(tlV3: v3, `export`: ExportKind, output: string) =
  var tlJson: JsonNode

  if `export` in {exV1, exV2}:
    # v1/v2 cannot represent transitions; they are silently dropped.
    if not tlV3.isLinear:
      error "No chunks available for export"

    # An audio-only input given a picture layer has a canvas with no source
    # under it: the audio is then what the timeline is of.
    var source: string = ""
    if tlV3.hasBaseVideo and tlV3.v[0][0].src != nil:
      source = tlV3.v[0][0].src[]
    elif tlV3.hasBaseAudio and tlV3.a[0][0].src != nil:
      source = tlV3.a[0][0].src[]

    let clips2 {.cursor.} = tlV3.clips2
    let tb = tlV3.tb
    if `export` == exV2:
      tlJson = %v2(source: source, tb: tb, clips: clips2, effects: tlV3.effects)
    else:
      tlJson = %v1(source: source, chunks: tlV3.v1Chunks, tb: tb)
  else:
    tlJson = %tlV3

  if output == "-":
    echo pretty(tlJson)
  else:
    try: writeWhole(output, pretty(tlJson))
    except IOError: error "Cannot write to: " & output
