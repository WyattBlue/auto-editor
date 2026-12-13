from std/math import round, ceil

# As slow as the fastest speed is fast, for a clip whose length comes from
# its source. The float32 a speed is stored as, so the bound itself passes.
const minSpeed* = float64(float32(1 / 99999))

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
