import std/math

type Code* = enum
  standard, ass, display

# Past this a float no longer holds every whole number.
const maxUnits = 9e15

func add2(s: var string, n: int64) {.inline.} =
  s.add char(ord('0') + n div 10)
  s.add char(ord('0') + n mod 10)

func toTimecode*(secs: float, fmt: Code): string =
  # Built at its final size, its digits written by hand: strformat reserves
  # several times the length, which a timeline holding a timecode per clip
  # then keeps, and takes most of the time an MLT export spends.
  result = newStringOfCap(13)
  var seconds = secs
  if seconds < 0:
    result.add '-'
    seconds = -seconds

  # Quantize to the format's precision before splitting into h/m/s, so a
  # seconds field that would format as 60 carries into the minute
  # (59.9996 -> 00:01:00.000, not 00:00:60.000).
  let perSec: int64 = case fmt
    of standard: 1000
    of ass: 100
    of display: 1
  let scaled = round(seconds * perSec.float)
  let units = (if scaled < maxUnits: int64(scaled) else: int64(maxUnits)) # Guards NaN

  let h = units div (3600 * perSec)
  if fmt == standard and h < 10: result.add '0'
  result.addInt h
  result.add ':'
  result.add2 units div (60 * perSec) mod 60
  result.add ':'
  result.add2 units div perSec mod 60
  let frac = units mod perSec
  case fmt:
  of standard:
    result.add '.'
    result.add char(ord('0') + frac div 100)
    result.add2 frac mod 100
  of ass:
    result.add '.'
    result.add2 frac
  of display: discard
