import std/[atomics, cpuinfo, locks, math, options, strformat, typedthreads]

when defined(emscripten) or defined(amd64) or defined(i386):
  import std/bitops

import ../[av, cache, ffmpeg, log]
import ../util/[bar, rational]
import ../lib/dnorm16

when defined(macosx):
  import ../lib/vtdecode

when defined(arm64) or defined(aarch64):
  type Vec8x16 {.importc: "uint8x16_t", header: "<arm_neon.h>".} = object

  proc neonLoad8(p: pointer): Vec8x16 {.importc: "vld1q_u8",
      header: "<arm_neon.h>".}
  proc neonEqual8(a, b: Vec8x16): Vec8x16 {.importc: "vceqq_u8",
      header: "<arm_neon.h>".}
  proc neonSumLong8(v: Vec8x16): uint16 {.importc: "vaddlvq_u8",
      header: "<arm_neon.h>".}

elif defined(emscripten):
  type V128 {.importc: "v128_t", header: "<wasm_simd128.h>".} = object

  proc wasmLoad(p: pointer): V128 {.importc: "wasm_v128_load",
      header: "<wasm_simd128.h>".}
  proc wasmEqual8(a, b: V128): V128 {.importc: "wasm_i8x16_eq",
      header: "<wasm_simd128.h>".}
  proc wasmBitmask8(v: V128): uint32 {.importc: "wasm_i8x16_bitmask",
      header: "<wasm_simd128.h>".}

elif defined(amd64) or defined(i386):
  type M128i {.importc: "__m128i", header: "<emmintrin.h>".} = object

  proc sseLoad(p: pointer): M128i {.importc: "_mm_loadu_si128",
      header: "<emmintrin.h>".}
  proc sseEqual8(a, b: M128i): M128i {.importc: "_mm_cmpeq_epi8",
      header: "<emmintrin.h>".}
  proc sseBitmask8(v: M128i): cint {.importc: "_mm_movemask_epi8",
      header: "<emmintrin.h>".}

proc countDifferentPixels(a, b: ptr UncheckedArray[uint8], len: int): int32 =
  ## Count differing gray pixels using 16-byte vectors where available.
  var i = 0
  when defined(arm64) or defined(aarch64):
    while i + 16 <= len:
      let equalBytes = neonEqual8(neonLoad8(addr a[i]), neonLoad8(addr b[i]))
      result += 16 - int32(neonSumLong8(equalBytes) div 255)
      i += 16
  elif defined(emscripten):
    while i + 16 <= len:
      let equalMask = wasmBitmask8(wasmEqual8(wasmLoad(addr a[i]),
        wasmLoad(addr b[i])))
      result += 16 - int32(countSetBits(equalMask))
      i += 16
  elif defined(amd64) or defined(i386):
    while i + 16 <= len:
      let equalMask = uint32(sseBitmask8(sseEqual8(sseLoad(addr a[i]),
        sseLoad(addr b[i]))))
      result += 16 - int32(countSetBits(equalMask))
      i += 16

  while i < len:
    result += int32(ord(a[i] != b[i]))
    inc i

type
  VideoProcessor* = object
    formatCtx*: ptr AVFormatContext
    codecCtx*: ptr AVCodecContext
    tb*: AVRational
    videoIndex*: cint
    when defined(macosx):
      vt: VtDecoder ## decodes in place of `codecCtx` when set
      vtFormat: AVPixelFormat
      vtRange: AVColorRange

  CropRect = object
    x, y, w, h: cint

proc createFilterGraph(timeBase: AVRational, pixFmtName: string,
    width, height: cint, filter: string): (ptr AVFilterGraph,
    ptr AVFilterContext, ptr AVFilterContext) =
  var filterGraph: ptr AVFilterGraph = avfilter_graph_alloc()
  var bufferSrc: ptr AVFilterContext = nil
  var bufferSink: ptr AVFilterContext = nil

  if filterGraph == nil:
    error "Could not allocate filter graph"
  # The frame-threaded decoder already uses every core on camera footage, so
  # filter slice threads only add contention and handoff overhead.
  filterGraph.nb_threads = 1

  # Create buffer source with proper arguments
  let bufferArgs = cstring(
    &"video_size={width}x{height}:pix_fmt={pixFmtName}:" &
      &"time_base={timeBase.num}/{timeBase.den}:pixel_aspect=1/1"
  )

  var ret = avfilter_graph_create_filter(addr bufferSrc,
    avfilter_get_by_name("buffer"), "in", bufferArgs, nil, filterGraph)
  if ret < 0:
    error &"Cannot create buffer source with args: {bufferArgs}, error code: {ret}"

  # Create buffer sink
  ret = avfilter_graph_create_filter(addr bufferSink,
    avfilter_get_by_name("buffersink"), "out", nil, nil, filterGraph)
  if ret < 0:
    error "Cannot create buffer sink"

  # Parse and configure the filter chain
  var inputs = avfilter_inout_alloc()
  var outputs = avfilter_inout_alloc()

  if inputs == nil or outputs == nil:
    error "Could not allocate filter inputs/outputs"

  outputs.name = av_strdup("in")
  outputs.filter_ctx = bufferSrc
  outputs.pad_idx = 0
  outputs.next = nil

  inputs.name = av_strdup("out")
  inputs.filter_ctx = bufferSink
  inputs.pad_idx = 0
  inputs.next = nil

  let filterC = filter.cstring
  ret = avfilter_graph_parse_ptr(filterGraph, filterC, addr inputs, addr outputs, nil)
  if ret < 0:
    error "Could not parse filter graph"

  if avfilter_graph_config(filterGraph, nil) < 0:
    error "Could not configure filter graph"

  avfilter_inout_free(addr inputs)
  avfilter_inout_free(addr outputs)

  return (filterGraph, bufferSrc, bufferSink)

proc useVideoToolbox*(processor: var VideoProcessor, stream: ptr AVStream) =
  ## Decode with VideoToolbox where it can: several frames at once on the
  ## hardware is a few times faster than every core on the software decoder.
  when defined(macosx):
    let par = stream.codecpar
    let format = AVPixelFormat(par.format)
    let bits =
      if format in [AV_PIX_FMT_YUV420P, AV_PIX_FMT_YUVJ420P]: 8
      elif $format == "yuv420p10le": 10
      else: 0
    # Fields come out of the hardware as they went in; software weaves them.
    if bits == 0 or par.codec_id notin [ID_H264, ID_HEVC] or par.field_order > 1:
      return
    # The hardware takes about as long for any frame, where software takes
    # longer the more bits a frame has. Measured on an M-series Mac, they
    # break even near 100 kbit a frame: 3 Mbit/s at 30 fps.
    let bitRate =
      if par.bit_rate > 0: par.bit_rate else: processor.formatCtx.bit_rate
    let rate = stream.avg_frame_rate
    if rate.num <= 0 or rate.den <= 0 or
        bitRate.float * rate.den.float / rate.num.float < 100_000:
      return
    let fullRange = format == AV_PIX_FMT_YUVJ420P or par.color_range == 2
    processor.vt = openVtDecoder(par.codec_id == ID_HEVC, par.extradata,
      par.extradata_size, par.width, par.height, bits, fullRange)
    processor.vtFormat =
      if bits == 8: AV_PIX_FMT_NV12 else: av_get_pix_fmt("p010le")
    processor.vtRange = par.color_range

func pipelineFormat(processor: VideoProcessor,
    crop: CropRect): AVPixelFormat =
  ## The format a `FramePump`'s frames come in.
  when defined(macosx):
    if not processor.vt.isNil: return processor.vtFormat
  # Cropping moves data pointers, which can't land mid-byte, so FFmpeg skips
  # the left and top crop for 1-bit formats. Those frames go to gray first.
  if crop.w > 0 and processor.codecCtx.pix_fmt.isBitstream: AV_PIX_FMT_GRAY8
  else: processor.codecCtx.pix_fmt

proc pipelineGraph(processor: VideoProcessor, crop: CropRect,
    filter: string): (ptr AVFilterGraph, ptr AVFilterContext,
    ptr AVFilterContext) =
  let pixelFormat = processor.pipelineFormat(crop)
  let pixFmtName = $pixelFormat
  if pixFmtName == "":
    error &"Could not get pixel format name for format: {ord(pixelFormat)}"
  if crop.w > 0:
    createFilterGraph(processor.tb, pixFmtName, crop.w, crop.h, filter)
  else:
    createFilterGraph(processor.tb, pixFmtName, processor.codecCtx.width,
      processor.codecCtx.height, filter)

type FramePump = object
  ## Pulls a stream's decoded frames one at a time, cropped to `crop` when
  ## `crop.w` is set.
  processor: VideoProcessor
  crop: CropRect
  packet: ptr AVPacket
  frame: ptr AVFrame ## the frame `next` got; the caller may move it out
  graySws: ptr SwsContext
  grayFrame: ptr AVFrame
  untag, receiving, flushing: bool
  when defined(macosx):
    vt: VtDecoder
    vtKeyed: bool ## a keyframe has gone in, so what follows can be decoded
    vtYielded: bool
    vtLast: int64 ## pts of the last frame handed on
    # Set once VideoToolbox fails a frame: the software decoder, which hides
    # damage where it can, takes over after the last frame handed on, and its
    # frames are put in the format the graphs expect.
    fixFormat: AVPixelFormat
    fixSws: ptr SwsContext
    fixFrame: ptr AVFrame

proc open(pump: var FramePump, processor: VideoProcessor, crop: CropRect) =
  pump.processor = processor
  pump.crop = crop
  pump.packet = av_packet_alloc()
  pump.frame = av_frame_alloc()
  if pump.packet == nil or pump.frame == nil:
    error "Could not allocate packet/frame"

  let pixelFormat = processor.pipelineFormat(crop)
  when defined(macosx):
    pump.vt = processor.vt
  if pixelFormat == AV_PIX_FMT_GRAY8 and
      pixelFormat != processor.codecCtx.pix_fmt:
    pump.graySws = sws_alloc_context()
    pump.grayFrame = av_frame_alloc()
    if pump.graySws == nil or pump.grayFrame == nil:
      error "Could not allocate gray conversion"

  # Gray is the luma plane, but swscale converts YUV tagged with a color matrix
  # to gray through RGB, since gray has none. Untagged, it reads luma directly
  # at a fraction of the cost.
  pump.untag = not pixelFormat.isRgb

proc close(pump: var FramePump) =
  av_packet_free(addr pump.packet)
  av_frame_free(addr pump.frame)
  sws_free_context(addr pump.graySws)
  av_frame_free(addr pump.grayFrame)
  when defined(macosx):
    if not pump.vt.isNil: pump.vt.close()
    sws_free_context(addr pump.fixSws)
    av_frame_free(addr pump.fixFrame)
  avcodec_free_context(addr pump.processor.codecCtx)

proc finish(pump: var FramePump) =
  let frame = pump.frame
  let crop = pump.crop
  if crop.w > 0:
    # Clamp to this frame: the stream can change resolution mid-way.
    let cw = min(crop.w, frame.width)
    let ch = min(crop.h, frame.height)
    let cx = min(crop.x, frame.width - cw)
    let cy = min(crop.y, frame.height - ch)
    cropView(frame, cx, cy, frame.width - cw - cx, frame.height - ch - cy)
  if pump.untag:
    frame.colorspace = AVColorSpace(2) # AVCOL_SPC_UNSPECIFIED

when defined(macosx):
  proc releaseVtFrame(opaque: pointer, data: ptr uint8) {.cdecl.} =
    vtRelease(opaque)

  proc toSoftware(pump: var FramePump) =
    pump.vt.close()
    pump.vt = nil
    pump.flushing = false
    pump.fixFormat = pump.processor.vtFormat
    pump.fixSws = sws_alloc_context()
    pump.fixFrame = av_frame_alloc()
    let formatCtx = pump.processor.formatCtx
    let sought =
      if pump.vtYielded:
        av_seek_frame(formatCtx, pump.processor.videoIndex, pump.vtLast,
          AVSEEK_FLAG_BACKWARD)
      else: -1
    if pump.fixSws == nil or pump.fixFrame == nil or (sought < 0 and
        av_seek_frame(formatCtx, -1, 0, AVSEEK_FLAG_BACKWARD) < 0):
      error "Could not start decoding over"

  proc nextVt(pump: var FramePump): bool =
    ## The next frame VideoToolbox decodes; false once the stream is over, or,
    ## with `pump.vt` set to nil, when the rest is for the software decoder.
    let frame = pump.frame
    var got: VtFrame
    while true:
      while pump.vt.receive(got):
        # A failed frame is counted before any frame after it is let out.
        if pump.vt.errors > 0:
          vtRelease(got.buffer)
          break
        if got.skip or got.pts == AV_NOPTS_VALUE:
          vtRelease(got.buffer)
          continue
        frame.format = pump.processor.vtFormat.cint
        frame.width = got.width
        frame.height = got.height
        frame.pts = got.pts
        frame.color_range = pump.processor.vtRange
        for p in 0 .. 1:
          frame.data[p] = got.data[p]
          frame.linesize[p] = got.stride[p]
        # The frame is the decoder's own memory, read in place.
        frame.buf[0] = av_buffer_create(got.data[0],
          csize_t(got.stride[0] * got.height), releaseVtFrame, got.buffer, 1)
        if frame.buf[0] == nil:
          vtRelease(got.buffer)
          error "Could not allocate packet/frame"
        pump.vtYielded = true
        pump.vtLast = got.pts
        return true
      if pump.vt.errors > 0:
        pump.toSoftware()
        return false
      if pump.flushing:
        return false

      let packet = pump.packet
      if av_read_frame(pump.processor.formatCtx, packet) < 0:
        pump.vt.flush()
        pump.flushing = true
        continue
      if packet.stream_index == pump.processor.videoIndex:
        if (packet.flags and AV_PKT_FLAG_KEY) != 0: pump.vtKeyed = true
        if pump.vtKeyed and packet.size > 0:
          let pts = if packet.pts != AV_NOPTS_VALUE: packet.pts else: packet.dts
          pump.vt.send(packet.data, packet.size, pts, packet.dts,
            (packet.flags and AV_PKT_FLAG_DISCARD) != 0)
      av_packet_unref(packet)

proc next(pump: var FramePump): bool =
  ## Put the next frame in `pump.frame`; false once the stream is over.
  let frame = pump.frame
  let codecCtx = pump.processor.codecCtx
  av_frame_unref(frame)
  when defined(macosx):
    if not pump.vt.isNil:
      if pump.nextVt():
        pump.finish()
        return true
      if not pump.vt.isNil: return false
  # A packet's frames are received until the decoder wants more; then the
  # next packet is read.
  while true:
    if pump.flushing:
      if avcodec_receive_frame(codecCtx, frame) < 0:
        return false
    elif pump.receiving:
      let ret = avcodec_receive_frame(codecCtx, frame)
      if ret == AVERROR_EAGAIN or ret == AVERROR_EOF:
        pump.receiving = false
        continue
      elif ret < 0:
        noteDecodeError &"Error receiving frame from decoder: {av_err2str(ret)}"
        pump.receiving = false
        continue
    else:
      if av_read_frame(pump.processor.formatCtx, pump.packet) < 0:
        discard avcodec_send_packet(codecCtx, nil)
        pump.flushing = true
        continue
      if pump.packet.stream_index == pump.processor.videoIndex:
        let ret = avcodec_send_packet(codecCtx, pump.packet)
        if ret < 0 and ret != AVERROR_EAGAIN:
          noteDecodeError &"Error sending packet to decoder: {av_err2str(ret)}"
        pump.receiving = ret >= 0
      av_packet_unref(pump.packet)
      continue

    frame.pts = bestPts(frame)
    if frame.pts == AV_NOPTS_VALUE:
      continue

    when defined(macosx):
      if pump.vtYielded and frame.pts <= pump.vtLast:
        continue
      if pump.fixFrame != nil and frame.format != pump.fixFormat.cint:
        let fixed = pump.fixFrame
        av_frame_unref(fixed)
        fixed.format = pump.fixFormat.cint
        fixed.width = frame.width
        fixed.height = frame.height
        # Only the layout changes: the values stay the decoder's.
        fixed.color_range = frame.color_range
        fixed.colorspace = frame.colorspace
        if sws_scale_frame(pump.fixSws, fixed, frame) < 0:
          error "Could not convert a decoded frame"
        fixed.pts = frame.pts
        av_frame_unref(frame)
        av_frame_move_ref(frame, fixed)

    if pump.grayFrame != nil:
      let grayFrame = pump.grayFrame
      av_frame_unref(grayFrame)
      grayFrame.format = AV_PIX_FMT_GRAY8.cint
      grayFrame.width = frame.width
      grayFrame.height = frame.height
      if sws_scale_frame(pump.graySws, grayFrame, frame) < 0:
        error "Could not convert frame to gray"
      grayFrame.pts = frame.pts
      av_frame_unref(frame)
      av_frame_move_ref(frame, grayFrame)
    pump.finish()
    return true

iterator videoPipeline*(processor: VideoProcessor, filter: string): ptr AVFrame =
  ## Decode and run each frame through `filter`.
  var filteredFrame = av_frame_alloc()
  if filteredFrame == nil:
    error "Could not allocate packet/frame"
  defer: av_frame_free(addr filteredFrame)

  var pump: FramePump
  pump.open(processor, CropRect())
  defer: pump.close()

  var (filterGraph, bufferSrc, bufferSink) =
    processor.pipelineGraph(CropRect(), filter)
  defer: avfilter_graph_free(addr filterGraph)

  while pump.next():
    if av_buffersrc_write_frame(bufferSrc, pump.frame) < 0:
      if pump.flushing: continue
      error "Error adding frame to filter"
    if av_buffersink_get_frame(bufferSink, filteredFrame) < 0:
      continue
    yield filteredFrame
    av_frame_unref(filteredFrame)

# Scaling and blurring a frame costs more than decoding it and FFmpeg does
# both on one thread, so decoded frames are filtered a batch at a time, each
# thread running its own copy of the graph.
const maxFilterThreads = 8

type
  FilterSlot = object
    src, dst: ptr AVFrame
    strict: bool ## `src` failing to enter the graph is an error
    entered: bool ## the graph took `src`
    ok: bool ## `dst` holds the filtered `src`

  FilterPool = object
    lock: Lock
    wake, done: Cond
    gen, busy, helpers, count: int
    quit: bool
    next: Atomic[int]
    slots: array[maxFilterThreads, FilterSlot]
    graphs: array[maxFilterThreads, ptr AVFilterGraph]
    srcs, sinks: array[maxFilterThreads, ptr AVFilterContext]
    threads: array[maxFilterThreads - 1, Thread[(ptr FilterPool, int)]]

proc drain(pool: ptr FilterPool, id: int) =
  while true:
    let i = pool.next.fetchAdd(1, moRelaxed)
    if i >= pool.count: break
    let slot = addr pool.slots[i]
    slot.entered = av_buffersrc_write_frame(pool.srcs[id], slot.src) >= 0
    slot.ok = slot.entered and
      av_buffersink_get_frame(pool.sinks[id], slot.dst) >= 0
    av_frame_unref(slot.src)

proc filterHelper(arg: (ptr FilterPool, int)) {.thread.} =
  let (pool, id) = arg
  var seen = 0
  while true:
    acquire(pool.lock)
    while pool.gen == seen and not pool.quit: wait(pool.wake, pool.lock)
    seen = pool.gen
    let quit = pool.quit
    release(pool.lock)
    if quit: break
    drain(pool, id)
    acquire(pool.lock)
    dec pool.busy
    if pool.busy == 0: signal(pool.done)
    release(pool.lock)

proc open(pool: var FilterPool, processor: VideoProcessor,
    crop: CropRect, filter: string) =
  initLock(pool.lock)
  initCond(pool.wake)
  initCond(pool.done)
  # On wasm each thread start takes a worker from a pool sized to the core
  # count, which FFmpeg's threads also draw from.
  pool.helpers =
    when defined(emscripten): 0
    else: clamp(countProcessors(), 1, maxFilterThreads) - 1
  for i in 0 .. pool.helpers:
    (pool.graphs[i], pool.srcs[i], pool.sinks[i]) =
      processor.pipelineGraph(crop, filter)
  for slot in pool.slots.mitems:
    slot.src = av_frame_alloc()
    slot.dst = av_frame_alloc()
    if slot.src == nil or slot.dst == nil:
      error "Could not allocate packet/frame"
  for i in 0 ..< pool.helpers:
    createThread(pool.threads[i], filterHelper, (addr pool, i + 1))

proc run(pool: var FilterPool, count: int) =
  ## Filter the first `count` slots, each `src` into its `dst`.
  pool.count = count
  pool.next.store(0)
  if pool.helpers > 0:
    acquire(pool.lock)
    pool.busy = pool.helpers
    inc pool.gen
    broadcast(pool.wake)
    release(pool.lock)
  drain(addr pool, 0)
  if pool.helpers > 0:
    acquire(pool.lock)
    while pool.busy > 0: wait(pool.done, pool.lock)
    release(pool.lock)

proc close(pool: var FilterPool) =
  if pool.helpers > 0:
    acquire(pool.lock)
    pool.quit = true
    broadcast(pool.wake)
    release(pool.lock)
    for i in 0 ..< pool.helpers:
      joinThread(pool.threads[i])
  for slot in pool.slots.mitems:
    av_frame_free(addr slot.src)
    av_frame_free(addr slot.dst)
  for i in 0 .. pool.helpers:
    avfilter_graph_free(addr pool.graphs[i])
  deinitCond(pool.wake)
  deinitCond(pool.done)
  deinitLock(pool.lock)

iterator motionness*(processor: var VideoProcessor, width, blur: int32,
    rect: Unorm24x4): Unorm16 =
  if width < 1:
    error "motion: width must be greater than 0"
  if blur < 0:
    error "motion: blur must be greater than or equal to 0"
  let (x, y, w, h) = unpackUnorm24x4(rect)
  if not(w > 0.0'f32 and h > 0.0'f32):
    error "motion: w and h must be greater than 0"
  var totalPixels: int = 0
  var firstTime: bool = true
  var prevIndex: int64 = -1
  var prevFrame: ptr UncheckedArray[uint8] = nil
  var currentFrame: ptr UncheckedArray[uint8] = nil

  defer:
    if prevFrame != nil:
      dealloc(prevFrame)
    if currentFrame != nil:
      dealloc(currentFrame)

  # gblur still runs every pass at sigma 0, so leave it out.
  let filter =
    if blur == 0: &"scale={width}:-1,format=gray"
    else: &"scale={width}:-1,format=gray,gblur=sigma={blur}"
  let crop: CropRect =
    if x != 0.0 or y != 0.0 or w != 1.0 or h != 1.0:
      # Crop before scaling so the analyzed region gets the full `width` resolution.
      let iw = processor.codecCtx.width
      let ih = processor.codecCtx.height
      let d = av_pix_fmt_desc_get(processor.codecCtx.pix_fmt)
      let (hsub, vsub) =
        if d == nil: (0, 0) else: (d.log2_chroma_w.int, d.log2_chroma_h.int)
      let hmask = not ((1.cint shl hsub) - 1)
      let vmask = not ((1.cint shl vsub) - 1)
      let cw = max(1'i32, int32(round(iw.float32 * w)))
      let ch = max(1'i32, int32(round(ih.float32 * h)))
      let cx = clamp(int32(round(iw.float32 * x)), 0'i32, iw - cw)
      let cy = clamp(int32(round(ih.float32 * y)), 0'i32, ih - ch)
      # Snap to the chroma subsampling so chroma stays lined up with luma.
      CropRect(x: cx and hmask, y: cy and vmask, w: max(cw and hmask, 1),
        h: max(ch and vmask, 1))
    else:
      CropRect()
  let videoStream = processor.formatCtx.streams[processor.videoIndex]
  let startPts = processor.formatCtx.startPts(videoStream)
  var pump: FramePump
  pump.open(processor, crop)
  defer: pump.close()
  var pool: FilterPool
  pool.open(processor, crop, filter)
  defer: pool.close()

  while true:
    var queued = 0
    while queued <= pool.helpers and pump.next():
      pool.slots[queued].strict = not pump.flushing
      av_frame_move_ref(pool.slots[queued].src, pump.frame)
      inc queued
    if queued == 0:
      break
    pool.run(queued)
    for slot in 0 ..< queued:
      if pool.slots[slot].strict and not pool.slots[slot].entered:
        error "Error adding frame to filter"
      if pool.slots[slot].ok:
        let filteredFrame = pool.slots[slot].dst
        let frameTime = ((filteredFrame.pts - startPts) * videoStream.time_base).float64
        let index = round(frameTime * processor.tb.float64).int64

        let pixels = filteredFrame.width.int * filteredFrame.height.int
        if pixels != totalPixels:
          # The stream can change resolution mid-way; frames of different sizes
          # aren't comparable, so start over as if this were the first frame.
          totalPixels = pixels
          prevFrame = cast[ptr UncheckedArray[uint8]](realloc(prevFrame, totalPixels))
          currentFrame = cast[ptr UncheckedArray[uint8]](realloc(currentFrame, totalPixels))
          firstTime = true

        # linesize includes alignment padding (e.g. width 400 -> stride 416), so
        # a flat copy of width*height bytes drifts rows; copy row by row.
        let stride = filteredFrame.linesize[0].int
        let rowBytes = filteredFrame.width.int
        if stride == rowBytes:
          copyMem(currentFrame, filteredFrame.data[0], totalPixels)
        else:
          for y in 0 ..< filteredFrame.height.int:
            copyMem(addr currentFrame[y * rowBytes],
              cast[pointer](cast[int](filteredFrame.data[0]) + y * stride), rowBytes)

        var value: Unorm16 = toUnorm16(0.0'f32)
        if not firstTime:
          # Calculate motion by comparing with previous frame
          let diffCount = countDifferentPixels(prevFrame, currentFrame, totalPixels)

          value = toUnorm16(float32(diffCount) / float32(totalPixels))
        else:
          firstTime = false

        # Yield value for each frame index between previous and current
        for _ in 0 ..< index - prevIndex:
          yield value

        swap(prevFrame, currentFrame)
        prevIndex = index
        av_frame_unref(filteredFrame)

proc motion*(bar: Bar, container: InputContainer, path: string, tb: AVRational,
    stream, width, blur: int32, rect: Unorm24x4, fresh = false): seq[Unorm16] =
  ## `fresh` says nothing has read `container` since it was opened.
  let cacheArgs = &"{stream},{width},{blur},{rect}"
  if not noCache:
    var cacheData = readCache[Unorm16](path, tb, "motion", cacheArgs)
    if cacheData.isSome:
      return move(cacheData.get())

  if stream < 0 or stream >= container.video.len:
    error &"motion: video stream '{stream}' does not exist."

  let (container, opened) = container.atStart(stream.int, fresh, path)
  defer:
    if opened: container.close()
  if stream >= container.video.len:
    error &"motion: video stream '{stream}' does not exist."

  let videoStream: ptr AVStream = container.video[stream]
  let errorsBefore = decodeErrors

  var processor = VideoProcessor(formatCtx: container.formatContext,
    codecCtx: initDecoder(videoStream.codecpar), tb: tb,
    videoIndex: videoStream.index)
  processor.useVideoToolbox(videoStream)

  let inaccurateDur =
    if videoStream.duration != AV_NOPTS_VALUE and videoStream.time_base.isValid:
      float(videoStream.duration) * float(videoStream.time_base * tb)
    else:
      container.duration * float(tb)
  bar.start(inaccurateDur, "Analyzing motion")

  var i: float = 0
  for value in processor.motionness(width, blur, rect):
    result.add value
    bar.tick(i)
    i += 1

  bar.`end`()

  if not noCache and decodeErrors == errorsBefore:
    writeCache(result, tb, path, "motion", cacheArgs)
