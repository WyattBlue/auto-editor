## Where the frames of a video fall on a timeline counted at another rate,
## and which of a source's frames shows at a time when each has its own.

from std/algorithm import upperBound
from std/math import floor, round

type OutClock* = object
  ## A constant frame rate laid over a timeline's time base. Frame `n` starts
  ## `n * a / b` timeline frames in.
  a, b: int64
  exact: bool # both small enough to multiply without overflow

func gcd(x, y: int64): int64 =
  var (x, y) = (x, y)
  while y != 0: (x, y) = (y, x mod y)
  x

func initOutClock*(tbNum, tbDen, fpsNum, fpsDen: int64): OutClock =
  ## A video at `fps` over a timeline counted at `tb`, both positive.
  let a = tbNum * fpsDen
  let b = tbDen * fpsNum
  let g = max(gcd(a, b), 1)
  result = OutClock(a: a div g, b: b div g)
  result.exact = result.a < (1'i64 shl 31) and result.b < (1'i64 shl 31)

func isUnit*(c: OutClock): bool {.inline.} =
  ## Whether every frame of the video is one frame of the timeline.
  c.a == c.b

func mulDiv(n, x, y: int64): tuple[quot, rem: int64] =
  ## `n * x / y`, with `x` and `y` under 2^31 so no product overflows.
  let whole = n div y
  let part = (n mod y) * x
  (whole * x + part div y, part mod y)

func posOf*(c: OutClock, n: int64): tuple[tick: int64, frac: float64] =
  ## The timeline frame that frame `n` of the video starts in, and how far
  ## into it, in [0, 1).
  if c.exact:
    let (quot, rem) = mulDiv(n, c.a, c.b)
    (quot, rem.float64 / c.b.float64)
  else:
    let x = n.float64 * (c.a.float64 / c.b.float64)
    (int64(floor(x)), x - floor(x))

func firstAt*(c: OutClock, tick: int64): int64 =
  ## The first frame of the video to start at or after timeline frame `tick`:
  ## for a timeline's length, how many frames the video has.
  if c.exact:
    let (quot, rem) = mulDiv(tick, c.b, c.a)
    quot + (if rem > 0: 1 else: 0)
  else:
    let x = tick.float64 * (c.b.float64 / c.a.float64)
    int64(floor(x)) + (if x > floor(x): 1 else: 0)

func nearestFrame*(times: seq[int64], t: int64): int =
  ## Of frames starting at the ascending `times`, the one that starts nearest
  ## to `t`.
  if times.len == 0: return 0
  let after = upperBound(times, t)
  if after == 0: return 0
  if after == times.len: return times.len - 1
  if times[after] - t < t - times[after - 1]: after else: after - 1

func frameAt*(times: seq[int64], stop: int64, t: float64): int =
  ## Of frames starting at the ascending `times`, the last ending at `stop`,
  ## the one showing at `t`: `times.len` once the last has ended.
  if times.len == 0 or t >= stop.float64: return times.len
  max(upperBound(times, int64(floor(t))) - 1, 0)

func loopedFrameAt*(times: seq[int64], stop: int64, t: float64): int =
  ## `frameAt` for frames that start over when the last ends, counting on
  ## through each repeat.
  if times.len == 0 or stop <= 0 or t < stop.float64:
    return frameAt(times, stop, t)
  let laps = floor(t / stop.float64)
  int(laps) * times.len + frameAt(times, stop, t - laps * stop.float64)

func snapped*(x: float64): float64 =
  ## `x`, or the whole number it is all but equal to: a position worked out
  ## from a source's times lands a hair off a timeline frame it should start.
  let whole = round(x)
  if abs(x - whole) < 1e-7: whole else: x
