import std/algorithm
from std/math import round, ceil

# As slow as the fastest speed is fast, for a clip whose length comes from
# its source. The float32 a speed is stored as, so the bound itself passes.
const minSpeed* = float64(float32(1 / 99999))

# Frame counts past this (thousands of years) are garbage; capping them as
# they're read lets start, length and offset be summed without overflow.
const maxFrames* = 1'i64 shl 40

func holdSpeed*(dur: int64): float64 =
  ## For an editor whose file can't carry a frame hold: a hold plays less
  ## than half a source frame over its length, which never leaves the frame.
  0.4 / dur.float64

# Far past any real timeline, and small enough that the lengths of every
# clip a source could give still add up inside int64.
const maxClipFrames = float64(1'i64 shl 40)

func clipBounds*[T: SomeInteger](startFrame, endFrame: T, speed: float64): (T, T)
    {.raises: [ValueError].} =
  if round(float64(endFrame - startFrame) / speed) == 0:
    return (T(0), T(0))
  let first = ceil(float64(startFrame) / speed)
  let last = ceil(float64(endFrame) / speed)
  # Float to int isn't range checked, and a NaN fails every comparison.
  if not (first >= 0 and last >= first and
      last < min(maxClipFrames, float64(high(T)))):
    raise newException(ValueError,
      "speed " & $speed & " makes a clip too long for the timeline")
  (T(first), T(last) - T(first))

func cutLengths*[T: SomeInteger](clipSpans: openArray[(T, T)], inLen: T): seq[T] =
  ## Gaps between kept source-domain spans, plus the leading and trailing gap.
  if clipSpans.len == 0 and inLen > 0:
    return @[inLen]

  if clipSpans.len > 0 and clipSpans[0][0] > 0:
    result.add clipSpans[0][0]

  for i in 0 ..< clipSpans.len - 1:
    let cutLen = clipSpans[i + 1][0] - clipSpans[i][1]
    if cutLen > 0:
      result.add cutLen

  if clipSpans.len > 0:
    let trailingCut = inLen - clipSpans[^1][1]
    if trailingCut > 0:
      result.add trailingCut

func chunkCuts*[T: SomeInteger](chunks: openArray[(T, T, bool)],
    inLens: openArray[T]): seq[T] =
  ## The cuts of a linear edit, from its chunks as (start, end, kept) and
  ## each input's length. Every input's chunks count from its own frame 0,
  ## one input after another. Clips can't give these: a clip's offset is
  ## rounded after dividing by its speed, so its source span is a guess.
  var spans: seq[(T, T)]
  var input = 0
  var prevEnd = T(0)

  template closeInput() =
    result.add cutLengths(spans,
      if input < inLens.len: inLens[input] else: prevEnd)

  for (start, stop, kept) in chunks:
    if start == 0 and prevEnd > 0:
      closeInput()
      spans.setLen 0
      inc input
    prevEnd = stop
    if kept:
      spans.add (start, stop)
  closeInput()

func clipCuts*[T: SomeInteger](clips: openArray[(T, T, float64)], inLen: T): seq[T] =
  ## The cuts one source's clips leave in it, from each clip's (offset,
  ## length, speed), in any order. An offset is the source frame divided by
  ## the speed, then rounded, so where a clip starts is only known to within
  ## `speed` frames: a gap before it shorter than that may be no gap at all,
  ## and isn't counted. At speed 0 a clip holds the frame at its offset.
  var spans: seq[(T, T, float64)]
  for (offset, dur, speed) in clips:
    if speed == 0:
      spans.add (offset, offset + 1, 0.0)
    else:
      spans.add (T(round(offset.float64 * speed)),
        T(round((offset + dur).float64 * speed)), speed)
  spans.sort(proc(a, b: (T, T, float64)): int = cmp(a[0], b[0]))

  var reached = T(0)
  for (start, stop, slack) in spans:
    let gap = start - reached
    if gap > 0 and gap.float64 >= slack:
      result.add gap
    reached = max(reached, stop)
  if inLen > reached:
    result.add inLen - reached
