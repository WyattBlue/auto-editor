import std/algorithm
from std/math import round
import ../[av, ffmpeg, log, timeline]
import ../util/rational

type
  SmartSpanKind* = enum
    ssEncode, ssCopy
  SmartSpan* = object
    kind*: SmartSpanKind
    srcStart*, srcEnd*: int64
    outStart*: int64
    rendered*: bool ## an encoded span of timeline frames `srcStart` up to
                    ## `srcEnd`, made by the timeline's renderer: a transition
  SmartPlanStats* = object
    copiedFrames*, encodedFrames*: int64
    copySpans*, encodeSpans*, encodeRuns*: int

func addSpan(spans: var seq[SmartSpan], kind: SmartSpanKind,
    srcStart, srcEnd, outStart: int64) =
  if srcEnd <= srcStart:
    return
  if spans.len > 0:
    let prev = spans[^1]
    let prevLen = prev.srcEnd - prev.srcStart
    if prev.kind == kind and prev.srcEnd == srcStart and
        prev.outStart + prevLen == outStart:
      spans[^1].srcEnd = srcEnd
      return
  spans.add SmartSpan(kind: kind, srcStart: srcStart, srcEnd: srcEnd,
    outStart: outStart)

func smartRenderPlan*(clips: openArray[Clip], keyframes: openArray[int64],
    sourceEnd: int64): seq[SmartSpan] =
  ## Copy only complete GOPs. Partial GOPs touching either side of an edit are
  ## re-encoded so the output still begins and ends on the requested frame.
  for clip in clips:
    let clipSrcEnd = clip.offset + clip.dur
    var cursor = clip.offset
    var i = lowerBound(keyframes, clip.offset)
    while i < keyframes.len:
      let keyframe = keyframes[i]
      if keyframe >= clipSrcEnd:
        break
      let gopEnd = if i + 1 < keyframes.len: keyframes[i + 1] else: sourceEnd
      let finalGopNeedsHold = i + 1 == keyframes.len and clipSrcEnd > sourceEnd
      if gopEnd > clipSrcEnd or gopEnd <= keyframe or finalGopNeedsHold:
        inc i
      else:
        result.addSpan(ssEncode, cursor, keyframe, clip.start + cursor - clip.offset)
        result.addSpan(ssCopy, keyframe, gopEnd, clip.start + keyframe - clip.offset)
        cursor = gopEnd
        inc i
    result.addSpan(ssEncode, cursor, clipSrcEnd, clip.start + cursor - clip.offset)

func outsideWindows*(clips: openArray[Clip], windows: openArray[TransitionWindow],
    tlLen: int64): tuple[ok: bool, parts: seq[Clip], windows: seq[Slice[int64]]] =
  ## The clips with the transition windows cut out of them, and the windows'
  ## frames, both in timeline order. A window blends whatever clips are under
  ## it; every other frame has to be one clip's, or it isn't `ok`.
  var spans: seq[Slice[int64]]
  for w in windows:
    let span = max(w.start, 0) .. min(w.start + w.dur, tlLen) - 1
    if span.len > 0: spans.add span
  spans.sort(proc(a, b: Slice[int64]): int = cmp(a.a, b.a))
  for i in 1 ..< spans.len:
    if spans[i].a <= spans[i - 1].b: return

  for clip in clips:
    var at = clip.start
    let stop = clip.start + clip.dur
    template part(upTo: int64) =
      if upTo > at:
        var piece = clip
        piece.start = at
        piece.offset = clip.offset + (at - clip.start)
        piece.dur = upTo - at
        result.parts.add piece
    for span in spans:
      if span.b < at: continue
      if span.a >= stop: break
      part(span.a)
      at = max(at, span.b + 1)
    part(stop)
  result.parts.sort(proc(a, b: Clip): int = cmp(a.start, b.start))

  var expected = 0'i64
  var w = 0
  for piece in result.parts:
    while w < spans.len and spans[w].a == expected:
      expected = spans[w].b + 1
      inc w
    if piece.start != expected: return
    expected = piece.start + piece.dur
  while w < spans.len and spans[w].a == expected:
    expected = spans[w].b + 1
    inc w
  if expected != tlLen or w != spans.len: return
  result.ok = true
  result.windows = spans

func withRendered*(spans: openArray[SmartSpan],
    windows: openArray[Slice[int64]]): seq[SmartSpan] =
  ## `spans` with one more for each of `windows`, in output order.
  var w = 0
  template upTo(before: int64) =
    while w < windows.len and windows[w].a < before:
      result.add SmartSpan(kind: ssEncode, srcStart: windows[w].a,
        srcEnd: windows[w].b + 1, outStart: windows[w].a, rendered: true)
      inc w
  for span in spans:
    upTo(span.outStart)
    result.add span
  upTo(high(int64))

func smartPlanStats*(spans: openArray[SmartSpan]): SmartPlanStats =
  var inEncodeRun = false
  for span in spans:
    let frames = span.srcEnd - span.srcStart
    case span.kind
    of ssCopy:
      result.copiedFrames += frames
      inc result.copySpans
      inEncodeRun = false
    of ssEncode:
      result.encodedFrames += frames
      inc result.encodeSpans
      if not inEncodeRun:
        inc result.encodeRuns
      inEncodeRun = true

func averageGopFrames*(keyframes: openArray[int64], sourceEnd: int64): int64 =
  var frames, count = 0'i64
  for i, keyframe in keyframes:
    let gopEnd = if i + 1 < keyframes.len: keyframes[i + 1] else: sourceEnd
    if gopEnd > keyframe:
      frames += gopEnd - keyframe
      inc count
  if count == 0:
    return max(sourceEnd, 1)
  return max(frames div count, 1)

func restartFrames(encoder: string, averageGop: int64): int64 =
  ## What starting an encode run costs, in frames of a full render. Timed at
  ## 720p: libx264, which stays open between runs, takes 3 ms, and libsvtav1
  ## and libx265, opened again for each, 40 ms and up to 55 ms. A run also
  ## decodes from the keyframe before it, half a GOP on average, at a tenth
  ## of what a frame costs to encode. Other encoders keep a whole GOP's
  ## worth, a guess on the safe side.
  let opening =
    case encoder
    of "libx264": 6'i64
    of "libx265": 16
    of "libsvtav1": 24
    else: return max(averageGop, 1)
  opening + averageGop div 20

func smartPlanIsWorthwhile*(stats: SmartPlanStats, timelineFrames,
    sourceFrames, averageGop: int64, encoder: string): bool =
  ## Estimate work in full-render frame equivalents. Demuxing the source is
  ## substantially cheaper than decoding and encoding it.
  if stats.copiedFrames <= 0 or timelineFrames <= 0:
    return false
  let scanCost = max(sourceFrames, 0) div 32
  let restartCost = int64(stats.encodeRuns) * restartFrames(encoder, averageGop)
  return stats.encodedFrames + scanCost + restartCost < timelineFrames

proc applyPartialEncoderArgs*(encoder: ptr AVCodecContext, video: VideoSettings) =
  if video.bitrate >= 0:
    encoder.bit_rate = video.bitrate
  if video.crf >= 0:
    encoder.priv_data.setOpt("crf", video.crf)
  if video.preset != "":
    encoder.priv_data.setOpt("preset", video.preset)
  if video.gop >= 1:
    encoder.gop_size = video.gop.cint

func frameAt*(ts: int64, tb, fps: AVRational): int64 =
  int64(round(float(ts) * float(tb) * float(fps)))

proc encoderSupports*(encoder: ptr AVCodec, format: AVPixelFormat): bool =
  if encoder == nil:
    return false
  let pixFmts = encoder.supportedPixFmts
  if pixFmts == nil:
    return true
  var i = 0
  while pixFmts[i] != AV_PIX_FMT_NONE:
    if pixFmts[i] == format:
      return true
    inc i
  false

func limitedTwin*(format: AVPixelFormat): AVPixelFormat =
  ## The format with a full-range one's planes, which leaves the range to
  ## `color_range`, or none for any other format.
  if format == AV_PIX_FMT_YUVJ420P: AV_PIX_FMT_YUV420P
  elif format == AV_PIX_FMT_YUVJ422P: AV_PIX_FMT_YUV422P
  elif format == AV_PIX_FMT_YUVJ444P: AV_PIX_FMT_YUV444P
  else: AV_PIX_FMT_NONE

proc encodeFormat*(encoder: ptr AVCodec, format: AVPixelFormat): AVPixelFormat =
  ## The format `encoder` takes a source's `format` frames in without
  ## converting them, or none. Hardware encoders don't list the full-range
  ## formats, but take full-range frames under the plain format's name.
  if encoder.encoderSupports(format): format
  elif encoder.encoderSupports(format.limitedTwin): format.limitedTwin
  else: AV_PIX_FMT_NONE

type BitReader* = object
  data*: seq[uint8]
  pos*: int
  failed*: bool ## a read ran past the end or met a bad code; reads give 0

func rbspReader*(nal: openArray[uint8], header: int): BitReader =
  ## Reads a NAL unit's payload, past its `header` bytes, without the
  ## emulation prevention bytes.
  var zeros = 0
  for i in header ..< nal.len:
    let b = nal[i]
    if zeros >= 2 and b == 3:
      zeros = 0
    else:
      zeros = (if b == 0: zeros + 1 else: 0)
      result.data.add b

func bit*(r: var BitReader): int =
  if r.pos >= r.data.len * 8:
    r.failed = true
    return 0
  result = int((r.data[r.pos shr 3] shr (7 - (r.pos and 7))) and 1)
  inc r.pos

func bits*(r: var BitReader, n: int): int =
  for _ in 0..<n:
    result = result shl 1 or r.bit

func ue*(r: var BitReader): int =
  ## An Exp-Golomb code.
  var zeros = 0
  while r.bit == 0:
    inc zeros
    if zeros > 31:
      r.failed = true
      return 0
  (1 shl zeros) - 1 + r.bits(zeros)

# --- Annex B <-> four-byte-length NAL conversion, shared by H.264 and HEVC ---

func startCodeLen*(data: ptr UncheckedArray[uint8], size, pos: int): int =
  if pos + 3 <= size and data[pos] == 0 and data[pos + 1] == 0:
    if data[pos + 2] == 1:
      return 3
    if pos + 4 <= size and data[pos + 2] == 0 and data[pos + 3] == 1:
      return 4
  0

proc appendNal*(result: var seq[uint8], data: ptr UncheckedArray[uint8],
    first, last: int) =
  let size = last - first
  if size <= 0:
    return
  result.add uint8(size shr 24)
  result.add uint8(size shr 16)
  result.add uint8(size shr 8)
  result.add uint8(size)
  for i in first..<last:
    result.add data[i]

proc annexBToLengthPrefixed*(data: ptr uint8, size: int): seq[uint8] =
  let bytes = cast[ptr UncheckedArray[uint8]](data)
  var pos = 0
  while pos < size and startCodeLen(bytes, size, pos) == 0:
    inc pos
  if pos == size:
    result.setLen(size)
    if size > 0:
      copyMem(addr result[0], data, size)
    return

  while pos < size:
    let codeLen = startCodeLen(bytes, size, pos)
    if codeLen == 0:
      inc pos
    else:
      let nalStart = pos + codeLen
      var next = nalStart
      while next < size and startCodeLen(bytes, size, next) == 0:
        inc next
      result.appendNal(bytes, nalStart, next)
      pos = next

proc normalizeLengthPrefixed*(packet: ptr AVPacket,
    parameterSets: openArray[uint8], label: string, annexB: bool) =
  ## Rewrite a packet in place as four-byte-length NALs, converting it from
  ## Annex B when `annexB`, optionally prefixed with `parameterSets`,
  ## preserving the packet's timing fields. The caller says which layout it
  ## has: a length field of 256 to 511 reads as a start code.
  if not annexB and parameterSets.len == 0:
    return

  var payload: seq[uint8]
  if annexB:
    payload = annexBToLengthPrefixed(packet.data, packet.size.int)
  else:
    payload.setLen(packet.size.int)
    if payload.len > 0:
      copyMem(addr payload[0], packet.data, payload.len)
  let pts = packet.pts
  let dts = packet.dts
  let duration = packet.duration
  let flags = packet.flags
  let streamIndex = packet.stream_index
  let timeBase = packet.time_base
  av_packet_unref(packet)
  let total = parameterSets.len + payload.len
  if av_new_packet(packet, total.cint) < 0:
    error "Could not allocate normalized " & label & " packet"
  if parameterSets.len > 0:
    copyMem(packet.data, addr parameterSets[0], parameterSets.len)
  if payload.len > 0:
    copyMem(cast[pointer](cast[int](packet.data) + parameterSets.len),
      addr payload[0], payload.len)
  packet.pts = pts
  packet.dts = dts
  packet.duration = duration
  packet.flags = flags
  packet.stream_index = streamIndex
  packet.time_base = timeBase
