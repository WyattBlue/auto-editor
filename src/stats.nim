import std/[sets, strformat, strutils, tables]
from std/math import round
import ./[action, av, ffmpeg, log, timeline]
import ./lib/[cliputil, clock]
import ./vendor/csort/csort

type f64 = float64

func timeLine(title, ticks: string, secs: f64, per: string): string =
  let tc = toTimecode(secs, ass)
  let tp = (if tc.startsWith("-"): 9 else: 10)
  let tcp = (if tc.startsWith("-"): 12 else: 11)
  let endStr = (if per == "": "" else: " " & alignLeft(per, 7))

  let titlePart = alignLeft(title & ":", tp)
  let tcPart = alignLeft(tc, tcp)
  let ticksPart = alignLeft(&"({ticks})", 6)

  return &" - {titlePart} {tcPart} {ticksPart}{endStr}"

func timeFrame(title: string, ticks: int64, tb: f64, per = ""): string =
  timeLine(title, $ticks, ticks.f64 / tb, per)

func timeFrame(title: string, ticks, tb: f64, per = ""): string =
  timeLine(title, &"{ticks:.2f}", ticks / tb, per)

func mean(data: seq[int64]): f64 =
  var sum: int64 = 0
  for d in data:
    sum += d

  return sum.f64 / data.len.f64

func median(data: seq[int64]): f64 =
  if data.len == 0:
    return 0.0

  var sortedData = data
  sortedData.sort()

  let n = sortedData.len
  if n mod 2 == 1:
    return f64(sortedData[n div 2])
  else:
    let mid1 = sortedData[(n div 2) - 1]
    let mid2 = sortedData[n div 2]
    return (mid1 + mid2).f64 / 2

func round(a: f64): int64 =
  int64(math.round(a))

func clipCuts(tl: v3, sources: seq[string], inLens: seq[int64]): seq[int64] =
  ## Without an edit's chunks, the cuts are what the first track's clips
  ## leave of each source they play.
  var clips: Table[string, seq[(int64, int64, f64)]]
  for clip in tl.a[0]:
    if clip.src == nil:
      continue
    var speed = 1.0
    for effect in tl.effects[clip.effects]:
      if effect.kind == actSpeed:
        speed *= effect.val
    clips.mgetOrPut(clip.src[], @[]).add (clip.offset, clip.dur, speed)

  for i, path in sources:
    if path in clips:
      result.add clipCuts(clips[path], inLens[i])

func chunks(tl: v3): seq[(int64, int64, bool)] =
  ## A linear edit's chunks, and whether each became a clip.
  for chunk in tl.clips2:
    let group = tl.effects[chunk.effect]
    var kept = not group.isCut
    if kept:
      var speed = 1.0
      for effect in group:
        if effect.kind == actSpeed:
          speed *= effect.val
      # A chunk too short for its speed makes no clip.
      kept =
        try: clipBounds(chunk.start, chunk.`end`, speed)[1] != 0
        except ValueError: false
    result.add (chunk.start, chunk.`end`, kept)


proc preview*(tl: var v3, media: seq[string], lengths: MediaLengths) =
  ## `media` is the inputs an edit read, in order, or nothing for an imported
  ## timeline. `lengths` are those the edit already found, which spares
  ## reading those sources again.
  conwrite ""

  # An edit's inputs are counted as given: one named twice is there twice,
  # and one cut whole is in no clip.
  var sources = media
  if sources.len == 0:
    for src in tl.uniqueSources:
      sources.add src[]

  var known = lengths
  var inputLengths: seq[int64]
  var inputLength: int64 = 0
  for path in sources:
    if path notin known:
      let container = (try: av.open(path) except IOError as e: error e.msg)
      defer: container.close()
      known[path] = container.mediaLength()
    inputLengths.add round((known[path] * tl.tb).f64)
    inputLength += inputLengths[^1]

  let outputLength = tl.len
  let diff = outputLength - inputLength
  let tb: f64 = tl.tb.f64

  stdout.write("\nlength:\n")
  echo timeFrame("input", inputLength, tb, "100.0%")

  if inputLength != 0:
    let outputPercent = &"{round((outputLength.f64 / inputLength.f64) * 100, 2)}%"
    echo timeFrame("output", outputLength, tb, outputPercent)
    echo timeFrame("diff", diff, tb, &"{round((diff.f64 / inputLength.f64) * 100, 2)}%")
  else:
    echo timeFrame("output", outputLength, tb, "0.0%")
    echo timeFrame("diff", diff, tb, "0.0%")

  var clipLens: seq[int64] = @[]
  if tl.a.len == 0:
    if tl.v.len != 0:
      tl.a.add move(tl.v[0])
    else:
      tl.a.add @[]

  for clip in tl.a[0]:
    clipLens.add clip.dur

  stdout.write("clips:\n - amount:    " & $clipLens.len & "\n")
  if clipLens.len > 0:
    echo timeFrame("smallest", min(clipLens), tb)
    echo timeFrame("largest", max(clipLens), tb)
  if clipLens.len > 1:
    echo timeFrame("median", median(clipLens), tb)
    echo timeFrame("average", mean(clipLens), tb)

  let cutLens =
    if media.len > 0: chunkCuts(chunks(tl), inputLengths)
    else: clipCuts(tl, sources, inputLengths)
  stdout.write("cuts:\n - amount:    " & $cutLens.len & "\n")
  if len(cutLens) > 0:
    echo timeFrame("smallest", min(cutLens), tb)
    echo timeFrame("largest", max(cutLens), tb)
  if len(cutLens) > 1:
    echo timeFrame("median", median(cutLens), tb)
    echo timeFrame("average", mean(cutLens), tb)

  stdout.write("\n")
  stdout.flushFile()
