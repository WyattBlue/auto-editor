import std/[math, options, strformat]
import ../[av, cache, ffmpeg, log, resampler]
import ../lib/[audioutil, dnorm16]
import ../util/[bar, rational]

when defined(arm64) or defined(aarch64):
  type Vec16x8 {.importc: "int16x8_t", header: "<arm_neon.h>".} = object

  proc neonLoad16(p: ptr int16): Vec16x8 {.importc: "vld1q_s16", header: "<arm_neon.h>".}
  proc neonDup16(x: int16): Vec16x8 {.importc: "vdupq_n_s16", header: "<arm_neon.h>".}
  # Saturating abs: clamps -32768 -> 32767 rather than wrapping
  proc neonQAbs16(v: Vec16x8): Vec16x8 {.importc: "vqabsq_s16", header: "<arm_neon.h>".}
  proc neonMax16(a, b: Vec16x8): Vec16x8 {.importc: "vmaxq_s16", header: "<arm_neon.h>".}
  proc neonMaxAcross16(v: Vec16x8): int16 {.importc: "vmaxvq_s16",
      header: "<arm_neon.h>".}

elif defined(emscripten):
  type V128 {.importc: "v128_t", header: "<wasm_simd128.h>".} = object

  proc wasmSplat16(x: int16): V128 {.importc: "wasm_i16x8_splat",
      header: "<wasm_simd128.h>".}
  proc wasmLoad(p: pointer): V128 {.importc: "wasm_v128_load",
      header: "<wasm_simd128.h>".}
  proc wasmStore(p: pointer, v: V128) {.importc: "wasm_v128_store",
      header: "<wasm_simd128.h>".}
  proc wasmSubSat16(a, b: V128): V128 {.importc: "wasm_i16x8_sub_sat",
      header: "<wasm_simd128.h>".}
  proc wasmMax16(a, b: V128): V128 {.importc: "wasm_i16x8_max",
      header: "<wasm_simd128.h>".}
  # Saturating abs: max(v, 0 - v). wasm_i16x8_abs would wrap -32768, so use
  # sub_sat instead, which clamps -32768 -> 32767.
  proc wasmAbs16(v: V128): V128 {.inline.} = wasmMax16(v, wasmSubSat16(
      wasmSplat16(0), v))

elif defined(amd64) or defined(i386):
  type M128i {.importc: "__m128i", header: "<emmintrin.h>".} = object

  proc sseZero(): M128i {.importc: "_mm_setzero_si128", header: "<emmintrin.h>".}
  proc sseLoad(p: pointer): M128i {.importc: "_mm_loadu_si128", header: "<emmintrin.h>".}
  proc sseStore(p: pointer, v: M128i) {.importc: "_mm_storeu_si128",
      header: "<emmintrin.h>".}
  proc sseSubs16(a, b: M128i): M128i {.importc: "_mm_subs_epi16",
      header: "<emmintrin.h>".}
  proc sseMax16(a, b: M128i): M128i {.importc: "_mm_max_epi16", header: "<emmintrin.h>".}
  # Saturating abs: max(v, 0 - v) clamps -32768 -> 32767 (subs saturates).
  proc sseAbs16(v: M128i): M128i {.inline.} = sseMax16(v, sseSubs16(sseZero(), v))

type
  AudioIterator = ref object
    resampler: AudioResampler
    fifo: ptr AVAudioFifo
    exactSize: float64
    accumulatedError: float64
    sampleRate: cint
    channelCount: cint
    selectedChannel: int
    targetFormat: AVSampleFormat
    readBuffer: ptr uint8
    maxBufferSize: int
    written: int64 ## samples put in the FIFO so far

  AudioProcessor* = object
    `iterator`*: AudioIterator
    codecCtx*: ptr AVCodecContext
    audioIndex*: cint
    channel*: int = -1
    chunkDuration*: float64

func resolveAudioChannel*(layout: ptr AVChannelLayout, name: string): int {.raises: [].} =
  ## Resolve a friendly semantic name to its interleaved channel index.
  ## A mono signal is treated as left, right, and center.
  if name == "all":
    return -1
  if layout.nb_channels == 1 and name in ["left", "right", "center"]:
    return 0
  let code = audioChannelCode(name)
  if code == "":
    return -2
  result = av_channel_layout_index_from_string(layout, code.cstring).int

func resolveAudioChannelOrDefault*(layout: ptr AVChannelLayout,
    name: string): int {.raises: [].} =
  ## Supply conventional positions when a raw format has only a channel count.
  result = resolveAudioChannel(layout, name)
  if result < -1 and layout.order == 0 and layout.nb_channels > 0:
    let code = audioChannelCode(name)
    if code == "":
      return
    var fallback: AVChannelLayout
    {.cast(noSideEffect).}:
      av_channel_layout_default(addr fallback, layout.nb_channels)
    result = av_channel_layout_index_from_string(addr fallback, code.cstring).int

proc newAudioIterator(sampleRate: cint, channelLayout: ptr AVChannelLayout,
    chunkDuration: float64, channel = -1): AudioIterator =
  result = AudioIterator()
  result.sampleRate = sampleRate
  result.channelCount = channelLayout.nb_channels
  result.selectedChannel = channel
  result.targetFormat = AV_SAMPLE_FMT_S16
  result.exactSize = chunkDuration * float64(sampleRate)
  result.accumulatedError = 0.0
  var layoutRef: ref AVChannelLayout
  new(layoutRef)
  discard av_channel_layout_copy(addr layoutRef[], channelLayout)
  result.resampler = newAudioResampler(AV_SAMPLE_FMT_S16, layoutRef, sampleRate)

  result.fifo = av_audio_fifo_alloc(result.targetFormat, result.channelCount, 1024)
  if result.fifo == nil:
    error "Could not allocate audio FIFO"

  # Pre-allocate buffer for reading chunks. Rounding error accumulation means
  # a chunk can be up to ceil(exactSize) samples (truncating here made 29.97fps
  # @ 48kHz read 1602 samples into a 1601-sample buffer).
  result.maxBufferSize = int(ceil(result.exactSize))
  let ret = av_samples_alloc(addr result.readBuffer, nil, result.channelCount,
      result.maxBufferSize.cint, result.targetFormat, 0)
  if ret < 0:
    error "Could not allocate read buffer"

proc cleanup(iter: AudioIterator) =
  av_audio_fifo_free(iter.fifo)
  iter.fifo = nil
  av_freep(addr iter.readBuffer)

proc writeFrame(iter: AudioIterator, frame: ptr AVFrame) =
  try:
    let resampledFrames = iter.resampler.resample(frame)

    for resampledFrame in resampledFrames:
      let ret = av_audio_fifo_write(iter.fifo,
        cast[pointer](addr resampledFrame.data[0]), resampledFrame.nb_samples)
      if ret < resampledFrame.nb_samples:
        error "Could not write data to FIFO"
      iter.written += resampledFrame.nb_samples

      # Free the resampled frame (since AudioResampler allocated it)
      av_frame_free(addr resampledFrame)
  except ValueError as e:
    error &"Error resampling audio frame: {e.msg}"

proc gapBefore(iter: AudioIterator, frame: ptr AVFrame, tb: AVRational,
    startPts, origin: int64): int64 =
  ## The samples of silence the stream leaves between what's been written and
  ## `frame`: a stream that starts late, or stops for a while, has no packets
  ## there. `origin` is where the first sample written sits.
  let ts = bestPts(frame)
  if ts == AV_NOPTS_VALUE or not tb.isValid:
    return 0
  let pos = av_rescale_q(ts - startPts, tb,
    AVRational(num: 1, den: iter.sampleRate))
  audioGap(origin + iter.written, pos, iter.sampleRate)

proc writeSilence(iter: AudioIterator, samples: int) =
  var zeros = newSeq[int16](samples * iter.channelCount)
  var data = addr zeros[0]
  if av_audio_fifo_write(iter.fifo, cast[pointer](addr data),
      samples.cint) < samples:
    error "Could not write data to FIFO"
  iter.written += samples

proc hasChunk(iter: AudioIterator): bool =
  let availableSamples = av_audio_fifo_size(iter.fifo)
  let needed = ceil(iter.exactSize).int
  return availableSamples >= needed

proc readChunk(iter: AudioIterator): Unorm16 =
  # Calculate chunk size with accumulated error
  let sizeWithError = iter.exactSize + iter.accumulatedError
  let currentSize = min(round(sizeWithError).int, iter.maxBufferSize)
  iter.accumulatedError = sizeWithError - float64(currentSize)

  let samples = cast[ptr UncheckedArray[int16]](iter.readBuffer)
  let samplesRead = av_audio_fifo_read(
    iter.fifo, cast[pointer](addr iter.readBuffer), currentSize.cint
  )
  let totalSamples = samplesRead * iter.channelCount

  var maxAbs: int32 = 0
  if iter.selectedChannel >= 0:
    var i = iter.selectedChannel
    while i < totalSamples:
      let v = abs(int32(samples[i]))
      if v > maxAbs:
        maxAbs = v
        if maxAbs >= 32767:
          break
      i += iter.channelCount
    return toUnorm16(float32(maxAbs) / 32767.0'f32)

  when defined(arm64) or defined(aarch64):
    # Four independent accumulators hide the latency of the abs/max chain.
    var v0 = neonDup16(0'i16)
    var v1 = neonDup16(0'i16)
    var v2 = neonDup16(0'i16)
    var v3 = neonDup16(0'i16)
    var i = 0
    while i + 32 <= totalSamples:
      v0 = neonMax16(v0, neonQAbs16(neonLoad16(addr samples[i])))
      v1 = neonMax16(v1, neonQAbs16(neonLoad16(addr samples[i + 8])))
      v2 = neonMax16(v2, neonQAbs16(neonLoad16(addr samples[i + 16])))
      v3 = neonMax16(v3, neonQAbs16(neonLoad16(addr samples[i + 24])))
      i += 32
    var vmax = neonMax16(neonMax16(v0, v1), neonMax16(v2, v3))
    while i + 8 <= totalSamples:
      vmax = neonMax16(vmax, neonQAbs16(neonLoad16(addr samples[i])))
      i += 8
    maxAbs = int32(neonMaxAcross16(vmax))
    while i < totalSamples:
      let v = abs(int32(samples[i]))
      if v > maxAbs: maxAbs = v
      i += 1
  elif defined(emscripten):
    var v0 = wasmSplat16(0)
    var v1 = wasmSplat16(0)
    var i = 0
    while i + 16 <= totalSamples:
      v0 = wasmMax16(v0, wasmAbs16(wasmLoad(addr samples[i])))
      v1 = wasmMax16(v1, wasmAbs16(wasmLoad(addr samples[i + 8])))
      i += 16
    var vmax = wasmMax16(v0, v1)
    while i + 8 <= totalSamples:
      vmax = wasmMax16(vmax, wasmAbs16(wasmLoad(addr samples[i])))
      i += 8
    var lanes: array[8, int16]
    wasmStore(addr lanes[0], vmax)
    for lane in lanes:
      if int32(lane) > maxAbs: maxAbs = int32(lane)
    while i < totalSamples:
      let v = abs(int32(samples[i]))
      if v > maxAbs: maxAbs = v
      i += 1
  elif defined(amd64) or defined(i386):
    var v0 = sseZero()
    var v1 = sseZero()
    var i = 0
    while i + 16 <= totalSamples:
      v0 = sseMax16(v0, sseAbs16(sseLoad(addr samples[i])))
      v1 = sseMax16(v1, sseAbs16(sseLoad(addr samples[i + 8])))
      i += 16
    var vmax = sseMax16(v0, v1)
    while i + 8 <= totalSamples:
      vmax = sseMax16(vmax, sseAbs16(sseLoad(addr samples[i])))
      i += 8
    var lanes: array[8, int16]
    sseStore(addr lanes[0], vmax)
    for lane in lanes:
      if int32(lane) > maxAbs: maxAbs = int32(lane)
    while i < totalSamples:
      let v = abs(int32(samples[i]))
      if v > maxAbs: maxAbs = v
      i += 1
  else:
    for i in 0 ..< totalSamples:
      let v = abs(int32(samples[i]))
      if v > maxAbs:
        maxAbs = v
        if maxAbs >= 32767: break

  return toUnorm16(float32(maxAbs) / 32767.0'f32)

proc readChannelPeaks(iter: AudioIterator,
    channels: openArray[int]): seq[tuple[lo, hi: float32]] =
  ## Read one bucket once and calculate peaks for every requested channel.
  let sizeWithError = iter.exactSize + iter.accumulatedError
  let currentSize = min(round(sizeWithError).int, iter.maxBufferSize)
  iter.accumulatedError = sizeWithError - float64(currentSize)

  let samples = cast[ptr UncheckedArray[int16]](iter.readBuffer)
  let samplesRead = av_audio_fifo_read(
    iter.fifo, cast[pointer](addr iter.readBuffer), currentSize.cint
  )
  result = newSeq[tuple[lo, hi: float32]](channels.len)
  for outputIndex, channel in channels:
    var minV: int32 = 0
    var maxV: int32 = 0
    var i = channel
    while i < samplesRead * iter.channelCount:
      let v = int32(samples[i])
      if v < minV: minV = v
      if v > maxV: maxV = v
      i += iter.channelCount
    result[outputIndex] = (float32(minV) / 32768.0'f32, float32(maxV) / 32768.0'f32)

proc flushResampler(iter: AudioIterator) =
  # Flush the resampler by passing nil frame
  let flushedFrames = iter.resampler.resample(nil)

  for flushedFrame in flushedFrames:
    let ret = av_audio_fifo_write(iter.fifo, cast[pointer](addr flushedFrame.data[0]),
        flushedFrame.nb_samples)
    if ret < flushedFrame.nb_samples:
      error "Could not write flushed data to FIFO"
    av_frame_free(addr flushedFrame)

iterator channelPeaks*(processor: var AudioProcessor, container: InputContainer,
    audioStream: ptr AVStream, channels: seq[int]):
    tuple[startSample: int64, peaks: seq[tuple[lo, hi: float32]]] =
  ## Decode once and emit one peak pair per requested channel for each bucket.
  var frame = av_frame_alloc()
  if frame == nil:
    error "Could not allocate frame"

  defer:
    av_frame_free(addr frame)
    if processor.`iterator` != nil:
      processor.`iterator`.cleanup()
    avcodec_free_context(addr processor.codecCtx)

  var firstSamplePos: int64 = 0
  var bucketIdx: int64 = 0
  var spb: int64 = 0

  var reader = initFrameReader(container, processor.audioIndex,
    processor.codecCtx, frame)
  defer: reader.close()
  var decoded, tailDone = false
  var owed = 0'i64 # silence to write before the frame in hand
  while true:
    let iter = processor.`iterator`
    if iter != nil and iter.hasChunk():
      discard
    elif not decoded:
      if owed > 0:
        # A bucket at a time, so a long gap doesn't fill the FIFO.
        let n = min(owed, iter.maxBufferSize.int64)
        iter.writeSilence(n.int)
        owed -= n
        if owed == 0: iter.writeFrame(frame)
      elif reader.next():
        if iter == nil:
          processor.`iterator` = newAudioIterator(frame.sample_rate,
            addr frame.ch_layout, processor.chunkDuration)
          spb = round(processor.chunkDuration * float64(
              frame.sample_rate)).int64
          let tb = audioStream.time_base
          let ts = bestPts(frame)
          let pts = (if ts != AV_NOPTS_VALUE: ts - container.startPts(audioStream)
            else: 0'i64)
          firstSamplePos = (pts * int64(frame.sample_rate) * int64(
              tb.num)) div int64(tb.den)
        else:
          owed = iter.gapBefore(frame, audioStream.time_base,
            container.startPts(audioStream), firstSamplePos)
        if owed == 0: processor.`iterator`.writeFrame(frame)
      else:
        decoded = true
        if iter != nil: iter.flushResampler()
      continue
    elif not tailDone and iter != nil and av_audio_fifo_size(iter.fifo) > 0:
      tailDone = true
    else:
      break
    yield (firstSamplePos + bucketIdx * spb, iter.readChannelPeaks(channels))
    bucketIdx += 1

iterator loudness*(processor: var AudioProcessor, container: InputContainer): Unorm16 =
  var frame = av_frame_alloc()
  if frame == nil:
    error "Could not allocate frame"

  defer:
    av_frame_free(addr frame)
    if processor.`iterator` != nil:
      processor.`iterator`.cleanup()
    avcodec_free_context(addr processor.codecCtx)

  var reader = initFrameReader(container, processor.audioIndex,
    processor.codecCtx, frame)
  defer: reader.close()
  let audioStream = container.formatContext.streams[processor.audioIndex]
  let startPts = container.startPts(audioStream)
  var decoded, tailDone = false
  var owed = 0'i64 # silence to write before the frame in hand
  while true:
    let iter = processor.`iterator`
    if iter != nil and iter.hasChunk():
      discard
    elif not decoded:
      if owed > 0:
        # A chunk at a time, so a long gap doesn't fill the FIFO.
        let n = min(owed, iter.maxBufferSize.int64)
        iter.writeSilence(n.int)
        owed -= n
        if owed == 0: iter.writeFrame(frame)
      elif reader.next():
        if iter == nil:
          processor.`iterator` = newAudioIterator(frame.sample_rate,
            addr frame.ch_layout, processor.chunkDuration, processor.channel)
        # Chunk 0 is the timeline's time 0, wherever the stream starts.
        owed = processor.`iterator`.gapBefore(frame, audioStream.time_base,
          startPts, 0)
        if owed == 0: processor.`iterator`.writeFrame(frame)
      else:
        decoded = true
        if iter != nil: iter.flushResampler()
      continue
    # A partial last chunk still counts.
    elif not tailDone and iter != nil and av_audio_fifo_size(iter.fifo) > 0:
      tailDone = true
    else:
      break
    yield iter.readChunk()

proc audio*(bar: Bar, container: InputContainer, path: string, tb: AVRational,
    stream: int16, channel = -1, fresh = false): seq[Unorm16] =
  ## `fresh` says nothing has read `container` since it was opened.
  let cacheArgs = $stream & ":" & $channel
  if not noCache:
    var cacheData = readCache[Unorm16](path, tb, "audio", cacheArgs)
    if cacheData.isSome:
      return move(cacheData.get())

  if stream < 0 or stream >= container.audio.len:
    error &"audio: audio stream '{stream}' does not exist."

  let container = container.unread(fresh, path)
  defer:
    if not fresh: container.close()
  if stream >= container.audio.len:
    error &"audio: audio stream '{stream}' does not exist."

  let audioStream: ptr AVStream = container.audio[stream]
  let errorsBefore = decodeErrors

  var processor = AudioProcessor(codecCtx: initDecoder(audioStream.codecpar),
    audioIndex: audioStream.index, channel: channel, chunkDuration: av_inv_q(tb))

  let inaccurateDur =
    if audioStream.duration != AV_NOPTS_VALUE and audioStream.time_base.isValid:
      float(audioStream.duration) * float(audioStream.time_base * tb)
    else:
      container.duration * float(tb)
  bar.start(inaccurateDur, "Analyzing audio volume")

  result = newSeqOfCap[Unorm16](int(inaccurateDur) + 1)
  var i: float = 0
  for value in processor.loudness(container):
    result.add value
    bar.tick(i)
    i += 1

  bar.`end`()

  if not noCache and decodeErrors == errorsBefore:
    writeCache(result, tb, path, "audio", cacheArgs)

type WaveWindow* = object
  ## Audio peaks for a stretch of one channel, one (lo, hi) pair per bucket.
  sampleRate*: int
  samplesPerBucket*: int
  firstSample*: int64 ## sample index of peaks[0]
  peaks*: seq[tuple[lo, hi: float32]]

proc streamPeaks*(input: string, stream, samplesPerBucket: int,
    startSample = 0'i64, lengthSamples = -1'i64): seq[WaveWindow] =
  ## Peaks for every channel of audio `stream`, one window each in the
  ## layout's order, from a single decode that seeks to `startSample`.
  ## A negative `lengthSamples` runs to the end.
  if samplesPerBucket < 1: error "samples-per-bucket must be positive"
  var container = (try: av.open(input) except IOError as e: error e.msg)
  defer: container.close()
  if stream < 0 or stream >= container.audio.len:
    error "Audio stream out of range: " & $stream
  let audioStream = container.audio[stream]
  let rate = audioStream.codecpar.sample_rate
  if rate <= 0: error "Audio stream has invalid sample rate"
  let n = audioStream.codecpar.ch_layout.nb_channels.int
  var channels: seq[int]
  for c in 0 ..< n: channels.add c
  var processor = AudioProcessor(codecCtx: initDecoder(audioStream.codecpar),
    audioIndex: audioStream.index,
    chunkDuration: samplesPerBucket.float64 / rate.float64)
  if startSample > 0:
    let tb = audioStream.time_base
    container.seek((startSample * int64(tb.den)) div (int64(rate) * int64(tb.num)) +
      container.startPts(audioStream), stream = audioStream)
    avcodec_flush_buffers(processor.codecCtx)
  let endSample = if lengthSamples < 0: int64.high else: startSample + lengthSamples
  for _ in 0 ..< n:
    result.add WaveWindow(sampleRate: rate, samplesPerBucket: samplesPerBucket,
      firstSample: -1)
  let bar = initBar(BarType.none) # for the cancel flag
  for (bucketStart, peaks) in processor.channelPeaks(container, audioStream, channels):
    bar.tick(0)
    if bucketStart + samplesPerBucket > startSample:
      if bucketStart >= endSample: break
      for c in 0 ..< min(n, peaks.len):
        if result[c].firstSample < 0: result[c].firstSample = bucketStart
        result[c].peaks.add peaks[c]
  for w in result.mitems:
    if w.firstSample < 0: w.firstSample = startSample
