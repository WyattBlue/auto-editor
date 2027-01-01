import std/[math, sequtils, strformat, strutils, tables]
from std/os import getFileInfo
import ./[ffmpeg, log]
import ./lib/[audioutil, lang, suggest]
import ./util/rational

var useWebCodecs* = false

func isIsoBmff*(formatName: string): bool =
  "mp4" in formatName or "mov" in formatName

proc `|=`*(a: var cint, b: cint) =
  a = a or b

proc cropView*(frame: ptr AVFrame, left, top, right, bottom: cint) =
  ## Crop by moving `frame`'s data pointers; no pixels are copied. Offsets must
  ## be multiples of the chroma subsampling so chroma stays lined up with luma.
  frame.crop_left = csize_t(left)
  frame.crop_top = csize_t(top)
  frame.crop_right = csize_t(right)
  frame.crop_bottom = csize_t(bottom)
  # Without UNALIGNED, the left crop rounds down to keep the pointers aligned,
  # leaving a wider frame than asked for.
  if av_frame_apply_cropping(frame, AV_FRAME_CROP_UNALIGNED) < 0:
    error "Failed to crop frame"

proc supportedConfig[T](codec: ptr AVCodec,
    config: AVCodecConfig): ptr UncheckedArray[T] =
  var configPtr: pointer = nil
  if avcodec_get_supported_config(nil, codec, config, 0.cuint, addr configPtr, nil) < 0:
    return nil
  return cast[ptr UncheckedArray[T]](configPtr)

func holds*(formats: ptr UncheckedArray[AVPixelFormat], format: AVPixelFormat): bool =
  ## Whether an encoder's list of formats has `format`. One with no list
  ## takes any.
  if formats == nil:
    return true
  var i = 0
  while formats[i] != AV_PIX_FMT_NONE:
    if formats[i] == format:
      return true
    inc i

proc supportedPixFmts*(codec: ptr AVCodec): ptr UncheckedArray[AVPixelFormat] =
  supportedConfig[AVPixelFormat](codec, AV_CODEC_CONFIG_PIX_FORMAT)

proc supportedSampleFmts*(codec: ptr AVCodec): ptr UncheckedArray[AVSampleFormat] =
  supportedConfig[AVSampleFormat](codec, AV_CODEC_CONFIG_SAMPLE_FORMAT)

proc firstSupported[T: AVPixelFormat | AVSampleFormat](
    list: ptr UncheckedArray[T], fallback: T): T =
  if list == nil or list[0].cint == -1: return fallback
  list[0]

proc encoderOpens*(codec: ptr AVCodec): bool =
  ## Some encoders only reject a configuration at open time: hardware wrappers
  ## when no device is present, WebCodecs wrappers when the browser reports the
  ## config unsupported. Finding out costs a throwaway context.
  var ctx = avcodec_alloc_context3(codec)
  if ctx == nil:
    return false
  if codec.`type` == AVMEDIA_TYPE_VIDEO:
    ctx.width = 1280
    ctx.height = 720
    ctx.bit_rate = 2_000_000
    ctx.time_base = AVRational(num: 1, den: 25)
    ctx.framerate = AVRational(num: 25, den: 1)
    ctx.pix_fmt = firstSupported(codec.supportedPixFmts, AV_PIX_FMT_YUV420P)
  else:
    ctx.sample_rate = 48_000
    ctx.bit_rate = 128_000
    ctx.time_base = AVRational(num: 1, den: ctx.sample_rate)
    av_channel_layout_default(addr ctx.ch_layout, 2)
    ctx.sample_fmt = firstSupported(codec.supportedSampleFmts, ctx.sample_fmt)
  result = avcodec_open2(ctx, codec, nil) >= 0
  avcodec_free_context(addr ctx)

when defined(emscripten):
  proc findSoftwareEncoder(codec: ptr AVCodec): ptr AVCodec =
    if codec == nil:
      return
    var opaque: pointer = nil
    while true:
      let other = av_codec_iterate(addr opaque)
      if other == nil:
        return
      if other.id == codec.id and av_codec_is_encoder(other) != 0 and
          not ($other.name).endsWith("_web"):
        return other

  proc copyEncoderContext(src: ptr AVCodecContext,
      codec: ptr AVCodec): ptr AVCodecContext =
    ## Copy the public encoder configuration while allocating codec-private state
    ## for `codec`. AVCodecParameters carries format/profile/color/layout fields;
    ## the remaining timing and encoder controls live only on AVCodecContext.
    let par = avcodec_parameters_alloc()
    if par == nil:
      return nil
    defer:
      var ownedPar = par
      avcodec_parameters_free(addr ownedPar)
    if avcodec_parameters_from_context(par, src) < 0:
      return nil

    result = avcodec_alloc_context3(codec)
    if result == nil:
      return
    if avcodec_parameters_to_context(result, par) < 0:
      avcodec_free_context(addr result)
      return nil

    result.time_base = src.time_base
    result.framerate = src.framerate
    result.bit_rate_tolerance = src.bit_rate_tolerance
    result.global_quality = src.global_quality
    result.compression_level = src.compression_level
    result.flags = src.flags
    result.flags2 = src.flags2
    result.gop_size = src.gop_size
    result.max_b_frames = src.max_b_frames
    result.thread_type = src.thread_type
    result.thread_count = src.thread_count
    result.strict_std_compliance = src.strict_std_compliance

  proc configuredEncoderOpens(ctx: ptr AVCodecContext): bool =
    let probe = copyEncoderContext(ctx, ctx.codec)
    if probe == nil:
      return false
    result = avcodec_open2(probe, probe.codec, nil) >= 0
    var ownedProbe = probe
    avcodec_free_context(addr ownedProbe)

proc ensureEncoderTimeBase(ctx: ptr AVCodecContext) =
  if ctx.time_base.isValid:
    return
  if ctx.codec_type == AVMEDIA_TYPE_VIDEO:
    if not ctx.framerate.isValid:
      ctx.time_base = AVRational(num: 1, den: AV_TIME_BASE)
    else:
      ctx.time_base = av_inv_q(ctx.framerate)
  elif ctx.codec_type == AVMEDIA_TYPE_AUDIO:
    ctx.time_base = AVRational(num: 1, den: ctx.sample_rate)
  else:
    ctx.time_base = AVRational(num: 1, den: AV_TIME_BASE)

proc resolveEncoderContext*(ctx: var ptr AVCodecContext) =
  ## WebCodecs support depends on the complete configuration, so probe only
  ## after callers have populated the real context. If unsupported, rebuild the
  ## context with a software encoder before codec-private options are applied.
  when defined(emscripten):
    if ctx == nil or ctx.codec == nil:
      return
    ensureEncoderTimeBase(ctx)
    if not ($ctx.codec.name).endsWith("_web") or configuredEncoderOpens(ctx):
      return
    let software = findSoftwareEncoder(ctx.codec)
    if software == nil:
      return
    let replacement = copyEncoderContext(ctx, software)
    if replacement == nil:
      return
    avcodec_free_context(addr ctx)
    ctx = replacement

const codecAliases = {
  "h265": "hevc", "x265": "libx265", "x264": "libx264", "avc": "h264",
  "svtav1": "libsvtav1", "svt-av1": "libsvtav1", "opus": "libopus",
  "lame": "libmp3lame", "pcm": "pcm_s16le",
}

func codecAlias*(name: string): string {.raises: [].} =
  ## The encoder name for what people commonly call a codec, as `h265` for
  ## hevc. FFmpeg's own names are all lowercase.
  result = name.toLowerAscii
  for (alias, real) in codecAliases:
    if result == alias:
      return real

proc initCodec*(name: string): ptr AVCodec =
  let name = codecAlias(name)
  result = avcodec_find_encoder_by_name(name.cstring)
  if result == nil:
    let desc = avcodec_descriptor_get_by_name(name.cstring)
    if desc != nil:
      result = avcodec_find_encoder(desc.id)

const neverSuggest = ["h263", "libx264rgb", "prores_aw", "ac3_fixed",
  "mp2fixed", "pcm_bluray", "hdr"]

func suggestable(name: string): bool {.raises: [].} =
  name notin neverSuggest and not name.endsWith("_planar")

proc encoderNames(): seq[string] =
  var opaque: pointer = nil
  while true:
    let c = av_codec_iterate(addr opaque)
    if c == nil:
      break
    if av_codec_is_encoder(c) != 0:
      for name in [$c.name, $avcodec_get_name(c.id)]:
        if name.suggestable:
          result.add name
  for (alias, real) in codecAliases:
    if avcodec_find_encoder_by_name(real.cstring) != nil:
      result.add alias
  result = result.deduplicate()

proc unknownEncoder(name: string) {.noreturn.} =
  error &"Encoder not found: {name}{didYouMean(name, encoderNames())}"

proc initEnCtx(codec: ptr AVCodec): ptr AVCodecContext =
  let encoderCtx = avcodec_alloc_context3(codec)
  if encoderCtx == nil:
    error "Could not allocate encoder context"

  encoderCtx.sample_fmt = firstSupported(codec.supportedSampleFmts,
      encoderCtx.sample_fmt)

  return encoderCtx

proc initEncoder*(id: AVCodecID): (ptr AVCodec, ptr AVCodecContext) =
  let codec = avcodec_find_encoder(id)
  if codec == nil:
    error "Encoder not found: " & $id
  return (codec, initEnCtx(codec))

proc initEncoder*(name: string): (ptr AVCodec, ptr AVCodecContext) =
  let codec = initCodec(name)
  if codec == nil:
    unknownEncoder(name)
  return (codec, initEnCtx(codec))

proc findSoftwareDecoder(codecId: AVCodecID): ptr AVCodec =
  # FFmpeg's own VP8 decoder is built for WebP images, and would otherwise be
  # found first; libvpx is the one for VP8 video, with its alpha.
  if codecId == ID_VP8:
    let libvpx = avcodec_find_decoder_by_name("libvpx")
    if libvpx != nil: return libvpx
  when defined(emscripten):
    if codecId == ID_VP9:
      return avcodec_find_decoder_by_name("libvpx-vp9")
  return avcodec_find_decoder(codecId)

proc findDecoder*(codecId: AVCodecID): ptr AVCodec =
  ## The decoder `initDecoder` would open for `codecId`, or nil when this build
  ## has none. Some codecs FFmpeg demuxes have no decoder at all: Apple's
  ## Positional Audio Codec (the `apac` track in Spatial Audio recordings) is
  ## demuxed and tagged, but libavcodec ships nothing that can decode it.
  when defined(emscripten):
    if useWebCodecs:
      if codecId == ID_H264:
        result = avcodec_find_decoder_by_name("h264_webcodecs")
      elif codecId == ID_AAC:
        result = avcodec_find_decoder_by_name("aac_webcodecs")
      elif codecId == ID_AV1:
        result = avcodec_find_decoder_by_name("av1_webcodecs")
      elif codecId == ID_VP8:
        result = avcodec_find_decoder_by_name("vp8_webcodecs")
      elif codecId == ID_VP9:
        result = avcodec_find_decoder_by_name("vp9_webcodecs")
      elif codecId == ID_HEVC:
        result = avcodec_find_decoder_by_name("hevc_webcodecs")
  if result == nil:
    result = findSoftwareDecoder(codecId)

proc canDecode*(codecId: AVCodecID): bool =
  findDecoder(codecId) != nil

proc setOpt*(obj: pointer, name: cstring, value: int) {.inline.} =
  ## Sets an FFmpeg option on `obj`, ignoring one it doesn't have, since some
  ## encoders lack an option others take.
  discard av_opt_set_int(obj, name, value.int64, 0)

proc setOpt*(obj: pointer, name: cstring, value: string) {.inline.} =
  discard av_opt_set(obj, name, value.cstring, 0)

proc initDecoder*(codecpar: ptr AVCodecParameters,
    threads: cint = 0): ptr AVCodecContext =
  ## `threads` is FFmpeg's thread_count: 0 picks one per core.
  var codec = findDecoder(codecpar.codec_id)
  if codec == nil:
    error &"Decoder not found: {avcodec_get_name(codecpar.codec_id)}"

  result = avcodec_alloc_context3(codec)
  if result == nil:
    error "Could not allocate decoder ctx"

  result.thread_count = threads
  if result.codec_type == AVMEDIA_TYPE_VIDEO:
    result.thread_type = FF_THREAD_FRAME or FF_THREAD_SLICE

  let ret = avcodec_parameters_to_context(result, codecpar)
  if ret < 0:
    avcodec_free_context(addr result)
    error &"Failed to copy codec parameters: {av_err2str(ret)}"

  if avcodec_open2(result, codec, nil) < 0:
    when defined(emscripten):
      if useWebCodecs and
          codecpar.codec_id in [ID_H264, ID_AAC, ID_AV1, ID_VP8, ID_VP9, ID_HEVC]:
        avcodec_free_context(addr result)
        codec = findSoftwareDecoder(codecpar.codec_id)
        if codec != nil:
          result = avcodec_alloc_context3(codec)
          if result != nil:
            result.thread_count = threads
            if result.codec_type == AVMEDIA_TYPE_VIDEO:
              result.thread_type = FF_THREAD_FRAME or FF_THREAD_SLICE
            if avcodec_parameters_to_context(result, codecpar) >= 0 and
                avcodec_open2(result, codec, nil) >= 0:
              return
    avcodec_free_context(addr result)
    error "Could not open codec"

type InputContainer* = object
  formatContext*: ptr AVFormatContext
  packet*: ptr AVPacket
  video*: seq[ptr AVStream]
  audio*: seq[ptr AVStream]
  subtitle*: seq[ptr AVStream]

func fileUrl*(path: string): string =
  "file:" & path

proc openFormatCtx*(file: string): ptr AVFormatContext {.raises: [IOError].} =
  # For a name with `%d` in it FFmpeg picks the image demuxer without opening
  # the file, so one that isn't there would come back as an empty input.
  try: discard getFileInfo(file)
  except OSError: raise newException(IOError, &"Input file doesn't exist: {file}")
  # That demuxer otherwise reads `%d` as a frame number and opens
  # `shot0.png`, `shot1.png`, ... for `shot%d.png`.
  var options: ptr AVDictionary = nil
  discard av_dict_set(addr options, "pattern_type", "none", 0)
  let ret = avformat_open_input(addr result, fileUrl(file).cstring, nil, addr options)
  av_dict_free(addr options)
  if ret == AVERROR(ENOENT):
    raise newException(IOError, &"Input file doesn't exist: {file}")
  elif ret == AVERROR_INVALIDDATA:
    raise newException(IOError, &"Invalid media data: {file}")
  elif ret != 0:
    raise newException(IOError, &"[{ret}] Could not open input file: {file}")

  if avformat_find_stream_info(result, nil) < 0:
    avformat_close_input(addr result)
    raise newException(IOError, "Could not find stream information")

proc open*(filename: string): InputContainer {.raises: [IOError].} =
  result.formatContext = openFormatCtx(filename)
  result.packet = av_packet_alloc()
  for i in 0 ..< result.formatContext.nb_streams:
    let stream: ptr AVStream = result.formatContext.streams[i]
    case stream.codecpar.codecType
    of AVMEDIA_TYPE_VIDEO:
      result.video.add(stream)
    of AVMEDIA_TYPE_AUDIO:
      result.audio.add(stream)
    of AVMEDIA_TYPE_SUBTITLE:
      result.subtitle.add(stream)
    else:
      discard

func duration*(container: InputContainer): float64 =
  if container.formatContext.duration != AV_NOPTS_VALUE:
    return float64(container.formatContext.duration) / AV_TIME_BASE
  return 0.0

proc quarterTurns*(par: ptr AVCodecParameters): int =
  ## How many times a player turns this video clockwise, by a quarter, to
  ## show it upright (its display matrix; a phone video's, say). auto-editor
  ## keeps the matrix on its output rather than turning the pixels.
  if par == nil: return 0
  let sd = av_packet_side_data_get(par.coded_side_data, par.nb_coded_side_data,
    AV_PKT_DATA_DISPLAYMATRIX)
  if sd == nil or sd.size < 36: return 0
  # The matrix's angle is counter-clockwise.
  let ccw = av_display_rotation_get(cast[ptr int32](sd.data))
  if ccw != ccw: return 0 # NaN: not a rotation
  floorMod(int(round(-ccw / 90)), 4)

proc startPts*(formatCtx: ptr AVFormatContext, stream: ptr AVStream): int64 =
  let start = formatCtx.start_time
  if start == ffmpeg.AV_NOPTS_VALUE: 0'i64
  else: av_rescale_q(start, AVRational(num: 1, den: AV_TIME_BASE), stream.time_base)

proc scanPackets(formatCtx: ptr AVFormatContext, stream: ptr AVStream,
    minDuration: int64): tuple[endPts, count: int64] =
  ## Read `stream`'s packets from where the demuxer is: the furthest packet
  ## end (a packet lasting at least `minDuration`), and how many there were.
  let packet = ffmpeg.av_packet_alloc()
  defer: ffmpeg.av_packet_free(addr packet)
  while ffmpeg.av_read_frame(formatCtx, packet) >= 0:
    if packet.stream_index == stream.index:
      inc result.count
      if packet.pts != ffmpeg.AV_NOPTS_VALUE:
        result.endPts = max(result.endPts, packet.pts + max(packet.duration, minDuration))
    ffmpeg.av_packet_unref(packet)

proc scanVideoLength*(formatCtx: ptr AVFormatContext, video: ptr AVStream): AVRational =
  ## A video stream's length read off its packets from where the demuxer is:
  ## the furthest packet end, or the frame count if they have no timestamps.
  let (endPts, frames) = scanPackets(formatCtx, video, 1)
  if endPts > 0:
    return (endPts - formatCtx.startPts(video)) * video.time_base
  if frames > 0 and video.avg_frame_rate.isValid:
    return AVRational(num: cint(frames * video.avg_frame_rate.den),
      den: video.avg_frame_rate.num)
  AVRational(num: 0, den: 1)

proc setActiveStream*(container: InputContainer,
    index: cint): seq[AVDiscard] {.discardable.} =
  ## Tell the demuxer to discard packets for every stream except `index`, so
  ## av_read_frame skips demuxing streams we don't decode (e.g. video while
  ## analyzing audio). Returns the levels the streams had, for
  ## restoreDiscards() to put back when the container is read again.
  let n = container.formatContext.nb_streams.int
  result = newSeq[AVDiscard](n)
  for i in 0 ..< n:
    let s = container.formatContext.streams[i]
    result[i] = s.discardLevel
    s.discardLevel = (if s.index == index: AVDISCARD_DEFAULT else: AVDISCARD_ALL)

proc restoreDiscards*(container: InputContainer, levels: seq[AVDiscard]) =
  ## A demuxer discards some streams by its own choice (mov, a data stream
  ## of zero-length samples), so the levels are put back, not cleared.
  # A demuxer can add streams as it reads (MPEG-TS); those keep their level.
  for i in 0 ..< min(levels.len, container.formatContext.nb_streams.int):
    container.formatContext.streams[i].discardLevel = levels[i]

const tailScan = 10 * AV_TIME_BASE
  ## How far before a container's stated end the scan for the audio's end
  ## starts.

proc audioEnd(formatCtx: ptr AVFormatContext, audio: ptr AVStream): int64 =
  ## The furthest end of `audio`'s packets, or 0 with none.
  # The last packets alone tell it, so read only the file's tail when the
  # demuxer can seek there: reading a whole file grows with its length.
  if formatCtx.duration != AV_NOPTS_VALUE and formatCtx.duration > tailScan:
    let start = (if formatCtx.start_time == AV_NOPTS_VALUE: 0'i64 else: formatCtx.start_time)
    let target = start + formatCtx.duration - tailScan
    if ffmpeg.av_seek_frame(formatCtx, -1, target, AVSEEK_FLAG_BACKWARD) >= 0:
      let targetPts = av_rescale_q(target, AVRational(num: 1, den: AV_TIME_BASE),
        audio.time_base)
      let endPts = scanPackets(formatCtx, audio, 0).endPts
      # Nothing past the seek's target means the tail isn't where the audio
      # ends: it stops sooner, the stated duration is too long, or the
      # timestamps jump back. Only the whole file tells then.
      if endPts > targetPts:
        result = endPts
  if result == 0:
    discard ffmpeg.av_seek_frame(formatCtx, -1, 0, AVSEEK_FLAG_BACKWARD)
    result = scanPackets(formatCtx, audio, 0).endPts

proc mediaLength*(container: InputContainer): AVRational =
  # Result is in seconds.
  let formatCtx = container.formatContext

  if container.audio.len > 0:
    let audio = container.audio[0]
    # Only the audio's packets count: let the demuxer skip the rest instead
    # of reading every video frame off the disk.
    let levels = container.setActiveStream(audio.index)
    defer: container.restoreDiscards(levels)
    let endPts = audioEnd(formatCtx, audio)
    return (if endPts > 0: endPts - formatCtx.startPts(audio) else: 0) *
      audio.time_base

  if container.video.len > 0:
    let video = container.video[0]
    if not video.time_base.isValid:
      return AVRational(num: 0, den: 1)
    if video.duration != AV_NOPTS_VALUE:
      return video.duration * video.time_base
    # Matroska, WebP and AVIF give streams no duration of their own.
    discard ffmpeg.av_seek_frame(formatCtx, -1, 0, AVSEEK_FLAG_BACKWARD)
    return scanVideoLength(formatCtx, video)

  error "No audio or video stream found"

type MediaLengths* = Table[string, AVRational]
  ## Lengths in seconds by path, for one edit: finding one reads the file.

proc mediaLength*(lengths: var MediaLengths, container: InputContainer,
    path: string): AVRational =
  ## `container`'s length, it being the file at `path`, read once per path.
  if path notin lengths:
    lengths[path] = container.mediaLength()
  lengths[path]

var decodeErrors* {.threadvar.}: int ## per thread, as a job's hooks are

proc noteDecodeError*(msg: string) {.raises: [].} =
  inc decodeErrors
  if decodeErrors == 1:
    warning &"{msg} (skipping packet; further decode errors are only counted)"

type FrameReader* = object
  ## Decodes one stream of a container to EOF, a frame per `next`.
  container: InputContainer
  codecCtx: ptr AVCodecContext
  frame*: ptr AVFrame
  index: cint
  levels: seq[AVDiscard]
  receiving, flushing: bool

proc initFrameReader*(container: InputContainer, index: cint,
    codecCtx: ptr AVCodecContext, frame: ptr AVFrame): FrameReader =
  # We decode a single stream to EOF here, so let the demuxer skip every other
  # stream instead of reading packets we'd only throw away (big win when
  # analyzing audio in a high-bitrate video file).
  FrameReader(container: container, codecCtx: codecCtx, frame: frame,
    index: index, levels: container.setActiveStream(index))

proc close*(r: FrameReader) =
  r.container.restoreDiscards(r.levels)

proc next*(r: var FrameReader): bool =
  ## Decode the next frame into `r.frame`; false once the stream is drained.
  let packet = r.container.packet
  while true:
    if r.receiving:
      let ret = avcodec_receive_frame(r.codecCtx, r.frame)
      if r.flushing:
        return ret == 0
      if ret == 0:
        return true
      r.receiving = false
      if ret != AVERROR_EAGAIN and ret != AVERROR_EOF:
        noteDecodeError &"Error receiving frame from decoder: {av_err2str(ret)}"
    elif av_read_frame(r.container.formatContext, packet) < 0:
      discard avcodec_send_packet(r.codecCtx, nil)
      r.flushing = true
      r.receiving = true
    else:
      if packet.stream_index == r.index:
        let ret = avcodec_send_packet(r.codecCtx, packet)
        if ret < 0 and ret != AVERROR_EAGAIN:
          noteDecodeError &"Error sending packet to decoder: {av_err2str(ret)}"
        else:
          r.receiving = true
      av_packet_unref(packet)

iterator decode*(container: InputContainer, index: cint, codecCtx: ptr AVCodecContext,
    frame: ptr AVFrame): ptr AVFrame =
  var r = initFrameReader(container, index, codecCtx, frame)
  defer: r.close()
  while r.next():
    yield frame

iterator flushDecode*(container: InputContainer, index: cint,
    codecCtx: ptr AVCodecContext, frame: ptr AVFrame,
    exactFrom: int64 = AV_NOPTS_VALUE): ptr AVFrame =
  ## Drain-first decode loop. Always pulls all available frames out of the decoder
  ## before sending more packets, so we never hit AVERROR(EAGAIN) on send, which would
  ## silently drop the packet.
  ## Frames timed before `exactFrom` that no other frame references are never
  ## decoded, so they aren't yielded. `codecCtx.skip_frame` is left as the last
  ## packet set it.
  var ret: cint
  let packet = container.packet
  var flushed = false

  while true:
    ret = avcodec_receive_frame(codecCtx, frame)
    if ret == 0:
      yield frame
    else:
      if ret != AVERROR_EAGAIN:
        break # AVERROR_EOF or fatal error

      if flushed:
        break

      ret = av_read_frame(container.formatContext, packet)
      if ret < 0:
        discard avcodec_send_packet(codecCtx, nil) # signal end-of-stream
        flushed = true
      else:
        if packet.stream_index == index:
          # Go by the packet's time, not the last frame out: decode order
          # runs ahead of display order by the reorder delay.
          codecCtx.skip_frame =
            if packet.pts != AV_NOPTS_VALUE and packet.pts < exactFrom:
              AVDISCARD_NONREF
            else: AVDISCARD_DEFAULT
          discard avcodec_send_packet(codecCtx, packet)
        av_packet_unref(packet)

proc startPts*(container: InputContainer, stream: ptr AVStream): int64 =
  ## The container's start time in `stream`'s time base, which is time 0 to
  ## the timeline. MPEG-TS, for one, starts its timestamps well past zero.
  container.formatContext.startPts(stream)

proc seek*(container: InputContainer, offset: int64, stream: ptr AVStream = nil) =
  let flags: cint = AVSEEK_FLAG_BACKWARD
  let streamIndex: cint = (if stream == nil: -1 else: stream.index)
  if av_seek_frame(container.formatContext, streamIndex, offset, flags) < 0:
    error "Error seeking frame"
  # Callers need to call `avcodec_flush_buffers()` after.

proc close*(container: InputContainer) =
  av_packet_free(addr container.packet)
  avformat_close_input(addr container.formatContext)

proc unread*(container: InputContainer, fresh: bool, path: string): InputContainer =
  ## A container on `path` that nothing has read, to read audio from:
  ## `container` when it is `fresh`, or the file opened again, which the
  ## caller closes. A seek back doesn't give the audio a just-opened file
  ## does: it restarts at the first video keyframe, past any audio before it,
  ## and the demuxer forgets which samples of an encoder's priming to trim.
  if fresh: container
  else: (try: open(path) except IOError as e: error e.msg)

proc atStart*(container: InputContainer, video: int, fresh: bool,
    path: string): tuple[cn: InputContainer, opened: bool] =
  ## A container to read video stream `video` from its first frame:
  ## `container`, rewound unless it is `fresh`, or for paletted video the
  ## file opened again, which the caller closes. A demuxer hands a palette
  ## over with the first packet it reads and not again after a seek, so a
  ## decoder started after a rewind draws every frame black.
  if fresh:
    return (container, false)
  let desc = av_pix_fmt_desc_get(AVPixelFormat(container.video[video].codecpar.format))
  if desc != nil and (desc.flags and AV_PIX_FMT_FLAG_PAL) != 0'u64:
    return ((try: open(path) except IOError as e: error e.msg), true)
  container.seek(0)
  (container, false)

type MediaCache* = ref object
  cns*: Table[ptr string, InputContainer]

proc newMediaCache*(): MediaCache =
  new(result)
  result.cns = initTable[ptr string, InputContainer]()

proc close*(cache: MediaCache) =
  for cn in cache.cns.values:
    cn.close()
  cache.cns.clear()

proc getContainer*(cache: MediaCache, src: ptr string): InputContainer =
  if src notin cache.cns:
    cache.cns[src] = (try: open(src[]) except IOError as e: error e.msg)
  return cache.cns[src]

# makeMedia sets at most frag_duration, movflags and a WebP's loop.
const MaxOutputOptions = 3

type OutputOptions* = object
  ## Small, inline option storage used while configuring the output muxer.
  items: array[MaxOutputOptions, tuple[key, value: string]]
  len: int

proc add*(options: var OutputOptions, key, value: sink string) =
  if options.len >= options.items.len:
    error "Too many output muxer options"
  options.items[options.len] = (key, value)
  inc options.len

type OutputContainer* = object
  file: string
  streams: seq[ptr AVStream] = @[]
  video*: seq[ptr AVStream] = @[]
  options*: OutputOptions
  formatCtx*: ptr AVFormatContext
  packet: ptr AVPacket
  started: bool = false
  streaming*: bool = false # consumers tail/mirror the file; writes must be append-only

proc openWrite*(file: string, format: ptr AVOutputFormat = nil): OutputContainer =
  ## Without a `format`, FFmpeg guesses one from the extension of `file`.
  let formatCtx: ptr AVFormatContext = nil
  # As a URL here too: a muxer can open its own output again by this name,
  # as mov does to move the index to the front.
  discard avformat_alloc_output_context2(addr formatCtx, format, nil,
    fileUrl(file).cstring)
  if formatCtx == nil:
    error "Could not create output context"

  # Never abandon interleaving. auto-editor feeds the muxer audio progressively
  # further ahead of video (audio is fully buffered upfront, video lags through
  # decode+encode), so the default 10s heuristic eventually flushes audio out of
  # interleave order — leaving it tens of MB ahead of its video in the file. Once
  # that happens, players seeking via the video cues land past the matching audio
  # and never play sound. 0 forces full interleaving (buffers the ahead stream,
  # which is the low-bitrate audio here, so memory stays small).
  formatCtx.max_interleave_delta = 0

  for i in 0 ..< formatCtx.nb_streams:
    if formatCtx.streams[i].codecpar.codec_type == AVMEDIA_TYPE_VIDEO:
      result.video.add formatCtx.streams[i]

  result.file = file
  result.formatCtx = formatCtx
  result.packet = av_packet_alloc()

proc addChapter*(self: var OutputContainer, start, stop: int64,
    timeBase: AVRational, title: string) =
  ## A chapter of the output over [start, stop) in `timeBase`. Only before
  ## encoding starts: the muxer writes chapters with its header.
  let ctx = self.formatCtx
  let chapter = cast[ptr AVChapter](av_mallocz(csize_t(sizeof(AVChapter))))
  if chapter == nil:
    error "Could not allocate chapter"
  let grown = av_realloc_array(ctx.chapters, csize_t(ctx.nb_chapters + 1),
    csize_t(sizeof(pointer)))
  if grown == nil:
    av_freep(addr chapter)
    error "Could not allocate chapter"
  ctx.chapters = cast[ptr UncheckedArray[ptr AVChapter]](grown)
  chapter.id = int64(ctx.nb_chapters) + 1
  chapter.time_base = timeBase
  chapter.start = start
  chapter.`end` = stop
  discard av_dict_set(addr chapter.metadata, "title", title.cstring, 0)
  ctx.chapters[ctx.nb_chapters] = chapter
  inc ctx.nb_chapters

proc addStreamFromTemplate*(self: var OutputContainer,
    streamT: ptr AVStream): ptr AVStream =
  let format = self.formatCtx

  let ctxT = initDecoder(streamT.codecpar)
  let codec: ptr AVCodec = ctxT.codec
  defer: avcodec_free_context(addr ctxT)

  # Assert that this format supports the requested codec.
  if avformat_query_codec(format.oformat, codec.id, FF_COMPLIANCE_NORMAL) == 0:
    let formatName = if format.oformat.name != nil: $format.oformat.name else: "unknown"
    let codecName = if codec.name != nil: $codec.name else: "unknown"
    error &"Format '{formatName}' does not support codec '{codecName}'"

  let stream: ptr AVStream = avformat_new_stream(format, codec)
  if stream == nil:
    error "Could not allocate output stream"
  self.streams.add stream
  let ctx: ptr AVCodecContext = avcodec_alloc_context3(codec)
  if ctx == nil:
    error "Could not allocate codec context"
  defer: avcodec_free_context(addr ctx)

  # Reset the codec tag assuming we are remuxing.
  if avcodec_parameters_to_context(ctx, streamT.codecpar) < 0:
    error "Could not copy codec parameters"
  ctx.codec_tag = 0

  # Some formats want stream headers to be separate
  if (format.oformat.flags and AVFMT_GLOBALHEADER) != 0:
    ctx.flags |= AV_CODEC_FLAG_GLOBAL_HEADER

  # Initialize stream codec parameters to populate the codec type. Subsequent changes to
  # the codec context will be applied just before encoding starts in `start_encoding()`.
  if avcodec_parameters_from_context(stream.codecpar, ctx) < 0:
    error "Could not set ctx parameters"

  return stream

# What the text subtitle encoders parse cues against: a dialogue line names
# the Default style, and the format line gives the fields of a packet.
const assHeader = """[Script Info]
ScriptType: v4.00+
PlayResX: 384
PlayResY: 288
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,16,&Hffffff,&Hffffff,&H0,&H0,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""

proc addCaptionStream*(self: var OutputContainer, codecId: AVCodecID,
    lang: Lang): (ptr AVStream, ptr AVCodecContext) =
  ## A text subtitle stream of `codecId`, with the open encoder that
  ## `writeCaptions` feeds cues through.
  let format = self.formatCtx
  let codec = avcodec_find_encoder(codecId)
  if codec == nil:
    error "No encoder for " & $avcodec_get_name(codecId) & " subtitles"
  if avformat_query_codec(format.oformat, codec.id, FF_COMPLIANCE_NORMAL) == 0:
    let formatName = if format.oformat.name != nil: $format.oformat.name else: "unknown"
    error &"Format '{formatName}' does not support codec '{codec.name}'"

  var ctx = avcodec_alloc_context3(codec)
  if ctx == nil:
    error "Could not allocate codec context"
  var returned = false
  defer: # the caller's only once it has it
    if not returned: avcodec_free_context(addr ctx)
  ctx.time_base = AVRational(num: 1, den: 1000)
  # avcodec_free_context frees the header, so it must be its own allocation.
  ctx.subtitle_header = cast[ptr uint8](av_strdup(assHeader.cstring))
  ctx.subtitle_header_size = assHeader.len.cint
  if (format.oformat.flags and AVFMT_GLOBALHEADER) != 0:
    ctx.flags |= AV_CODEC_FLAG_GLOBAL_HEADER
  if avcodec_open2(ctx, codec, nil) < 0:
    error "Could not open encoder '" & $codec.name & "'"

  let stream = avformat_new_stream(format, codec)
  if stream == nil:
    error "Could not allocate output stream"
  self.streams.add stream
  stream.time_base = ctx.time_base
  if avcodec_parameters_from_context(stream.codecpar, ctx) < 0:
    error "Could not set ctx parameters"
  if $lang != "und":
    discard av_dict_set(addr stream.metadata, "language", cstring($lang), 0)
  returned = true
  return (stream, ctx)

proc addStream*(self: var OutputContainer, codecName: string, rate: AVRational,
    lang: Lang,

width: cint = 640, height: cint = 480, layout: ref AVChannelLayout = nil): (
        ptr AVStream, ptr AVCodecContext) =
  let codec = initCodec(codecName)
  if codec == nil:
    unknownEncoder(codecName)
  let format = self.formatCtx

  # Assert that this format supports the requested codec.
  if avformat_query_codec(format.oformat, codec.id, FF_COMPLIANCE_NORMAL) == 0:
    let formatName = if format.oformat.name != nil: $format.oformat.name else: "unknown"
    error &"Format '{formatName}' does not support codec '{codecName}'"

  let stream: ptr AVStream = avformat_new_stream(format, codec)
  if stream == nil:
    error "Could not allocate new stream"
  self.streams.add stream
  var ctx: ptr AVCodecContext = avcodec_alloc_context3(codec)
  if ctx == nil:
    error "Could not allocate encoder context"
  var returned = false
  defer: # the caller's only once it has it
    if not returned: avcodec_free_context(addr ctx)

  # Some sane video defaults
  if codec.`type` == AVMEDIA_TYPE_VIDEO:
    ctx.pix_fmt = AV_PIX_FMT_YUV420P
    ctx.width = width
    ctx.height = height
    ctx.bit_rate = 0
    ctx.bit_rate_tolerance = 128000
    ctx.framerate = rate
    ctx.time_base = av_inv_q(rate)
    stream.avg_frame_rate = ctx.framerate
    stream.time_base = ctx.time_base
  # Some sane audio defaults
  elif codec.`type` == AVMEDIA_TYPE_AUDIO:
    ctx.sample_fmt = firstSupported(codec.supportedSampleFmts, ctx.sample_fmt)
    ctx.bit_rate = 0
    ctx.bit_rate_tolerance = 32000
    ctx.sample_rate = rate.num div rate.den
    stream.time_base = ctx.time_base
    if layout == nil:
      av_channel_layout_default(addr ctx.ch_layout, 2)
    else:
      discard av_channel_layout_copy(addr ctx.ch_layout, addr layout[])

  # Some formats want stream headers to be separate
  if (format.oformat.flags and AVFMT_GLOBALHEADER) != 0:
    ctx.flags |= AV_CODEC_FLAG_GLOBAL_HEADER

  # Initialize stream codec parameters to populate the codec type. Subsequent changes to
  # the codec context will be applied just before encoding starts in `startEncoding()`.
  if avcodec_parameters_from_context(stream.codecpar, ctx) < 0:
    error "Could not set ctx parameters"

  discard av_dict_set(addr stream.metadata, "language", ($lang).cstring, 0)
  returned = true
  return (stream, ctx)

proc startEncoding*(self: var OutputContainer) =
  if self.started:
    return

  self.started = true
  let outputCtx = self.formatCtx

  # Open the output file, if needed.
  if (outputCtx.oformat.flags and AVFMT_NOFILE) == 0:
    if avio_open(addr outputCtx.pb, fileUrl(self.file).cstring, AVIO_FLAG_WRITE) < 0:
      error &"Could not open output file '{self.file}'"
    if self.streaming:
      let pb = cast[ptr AVIOContext](outputCtx.pb)
      pb.seekable = 0
      pb.min_packet_size = 0

  let options: ptr AVDictionary = nil
  for i in 0..<self.options.len:
    let option = self.options.items[i]
    discard av_dict_set(addr options, option.key.cstring, option.value.cstring, 0)

  let ret = avformat_write_header(outputCtx, addr options)
  if ret < 0:
    error &"Write header: {av_err2str(ret)}"

  for i in 0..<self.options.len:
    let option = self.options.items[i]
    if av_dict_get(options, option.key.cstring, nil, 0) != nil:
      debug &"Option wasn't used: {option.key}={option.value}"

  av_dict_free(addr options)

proc open*(ctx: ptr AVCodecContext) =
  # Only for encoders
  ensureEncoderTimeBase(ctx)
  ctx.strict_std_compliance = FF_COMPLIANCE_EXPERIMENTAL
  # A failed avcodec_open2 nulls ctx.codec, so read it before the call.
  let codecName =
    if ctx.codec != nil and ctx.codec.name != nil: $ctx.codec.name
    else: "unknown"
  when defined(emscripten):
    let codecId = if ctx.codec != nil: ctx.codec.id else: ID_NONE
  let ret = avcodec_open2(ctx, ctx.codec, nil)
  if ret < 0:
    when defined(emscripten):
      if codecName.endsWith("_web"):
        error &"This browser cannot encode {avcodec_get_name(codecId)}"
    error &"Could not open encoder '{codecName}': {av_err2str(ret)}"

proc setProfileOrErr*(ctx: ptr AVCodecContext, to: string) =
  if ctx.codec == nil:
    error "This codec does not support profiles"

  let desc = avcodec_descriptor_get(ctx.codec.id)
  if desc == nil or desc.profiles == nil:
    error "This codec does not support profiles"

  const FF_PROFILE_UNKNOWN = -99

  var allProfiles: seq[string] = @[]
  var i = 0
  let profiles = cast[ptr UncheckedArray[AVProfile]](desc.profiles)
  while profiles[i].profile != FF_PROFILE_UNKNOWN:
    let name = $profiles[i].name
    if to.toLowerAscii == name.toLowerAscii:
      ctx.profile = profiles[i].profile
      return
    allProfiles.add name
    inc i

  let allow = allProfiles.mapIt("\"" & it.toLowerAscii & "\"").join(" ")
  let encName = $ctx.codec.name
  error &"`{to}` is not a valid profile for encoder: {encName}\nprofiles supported: {allow}"

proc mux*(self: var OutputContainer, packet: var AVPacket) =
  self.startEncoding()

  if packet.stream_index < 0 or cuint(packet.stream_index) >= self.formatCtx.nb_streams:
    error "Bad packet stream_index"

  let stream: ptr AVStream = self.streams[int(packet.stream_index)]

  # Rebase packet time
  let dst = stream.time_base
  if not packet.time_base.isValid:
    packet.time_base = dst
  elif packet.time_base == dst:
    discard
  else:
    av_packet_rescale_ts(addr packet, packet.time_base, dst)

  # Make another reference to the packet, as `av_interleaved_write_frame()`
  # takes ownership of the reference.
  if av_packet_ref(self.packet, addr packet) < 0:
    error "Failed to reference packet"

  let packetStream = self.packet.stream_index
  let packetPts = self.packet.pts
  let packetDts = self.packet.dts
  let packetDuration = self.packet.duration
  let ret = av_interleaved_write_frame(self.formatCtx, self.packet)
  if ret < 0:
    error &"Could not write packet: {av_err2str(ret)} " &
      &"(stream {packetStream}, pts {packetPts}, dts {packetDts}, " &
      &"duration {packetDuration}, timebase {dst.num}/{dst.den})"

iterator encode*(encoderCtx: ptr AVCodecContext, frame: ptr AVFrame,
    packet: ptr AVPacket): ptr AVPacket =
  let isFlush: bool = frame == nil

  let ret = avcodec_send_frame(encoderCtx, frame)
  if ret < 0:
    error &"Error sending frame to encoder: {ret}"

  while true:
    let receiveRet = avcodec_receive_packet(encoderCtx, packet)
    if receiveRet == AVERROR_EAGAIN or receiveRet == AVERROR_EOF:
      break
    elif receiveRet < 0:
      if isFlush:
        break
      else:
        error "Error receiving packet from encoder"

    yield packet # Nim requires iterator yield values

proc close*(outputCtx: ptr AVFormatContext) =
  let ret = av_write_trailer(outputCtx)
  if (outputCtx.oformat.flags and AVFMT_NOFILE) == 0:
    discard avio_closep(addr outputCtx.pb)
  avformat_free_context(outputCtx)
  if ret < 0:
    error &"Could not finalize output (disk full?): {av_err2str(ret)}"

proc close*(self: OutputContainer) =
  av_packet_free(addr self.packet)
  close(self.formatCtx)

proc abandon*(self: OutputContainer) =
  ## Free a container without finishing its file: one that was never started,
  ## or one an error stopped partway, whose file is left as far as it got.
  av_packet_free(addr self.packet)
  if self.formatCtx.pb != nil and
      (self.formatCtx.oformat.flags and AVFMT_NOFILE) == 0:
    discard avio_closep(addr self.formatCtx.pb)
  avformat_free_context(self.formatCtx)


proc name*(stream: ptr AVStream): string =
  ## The decoder that would decode `stream`, as findDecoder picks it.
  if stream == nil or stream.codecpar == nil:
    return ""

  let codec = findDecoder(stream.codecpar.codec_id)
  if codec != nil and codec.name != nil:
    return $codec.name

  return ""

proc initLayout*(layout: string): ref AVChannelLayout =
  if layout == "":
    error "Invalid layout"
  new(result)
  if av_channel_layout_from_string(addr result[], layout.cstring) < 0:
    error "Invalid layout"
  # A bare channel count ("2 channels", as WAV gives) names no speakers, and
  # encoders like aac refuse to open without them.
  if result.order == 0:
    av_channel_layout_default(addr result[], result.nb_channels)

proc channelNames*(layout: string): seq[string] =
  var parsed, defaulted: AVChannelLayout
  if av_channel_layout_from_string(addr parsed, layout.cstring) < 0:
    return
  let l = if parsed.order == 0:
    av_channel_layout_default(addr defaulted, parsed.nb_channels)
    addr defaulted
  else:
    addr parsed
  for i in 0 ..< l.nb_channels:
    var buf: array[32, char]
    let channel = av_channel_layout_channel_from_index(l, cuint(i))
    if av_channel_name(cast[cstring](addr buf[0]), csize_t(buf.len), channel) < 0:
      return @[]
    let name = audioChannelName($cast[cstring](addr buf[0]))
    if name.len == 0:
      return @[]
    result.add name

func canonicalName*(codec: ptr AVCodec): string =
  return $avcodec_get_name(codec.id)

func bestPts*(frame: ptr AVFrame): int64 =
  ## Frame pts, or the dts-derived best_effort_timestamp that pts-less
  ## containers (AVI) carry instead. AV_NOPTS_VALUE if neither is set;
  ## frames we build ourselves only set pts.
  if frame.pts != AV_NOPTS_VALUE: frame.pts
  else: frame.best_effort_timestamp

func time*(frame: ptr AVFrame, tb: AVRational): float64 =
  # `tb` should be AVStream.time_base.
  let ts = bestPts(frame)
  if ts == AV_NOPTS_VALUE:
    return -1.0
  return float(ts) * float(tb.num) / float(tb.den)

func dialogue*(assText: string): string =
  let textLen = assText.len
  # A `{` opens an override block only when a `}` follows somewhere; knowing
  # the last one up front avoids searching ahead from every `{`.
  let lastClose = assText.rfind('}')
  result = newStringOfCap(textLen) # the output is never longer than the input
  var
    i = 0
    curChar: char
    nextChar: char
    commaCount: int8 = 0
    state = false

  while commaCount < 8 and i < textLen:
    if assText[i] == ',':
      commaCount += 1
    i += 1

  while i < textLen:
    curChar = assText[i]
    nextChar = (if i + 1 >= textLen: '\0' else: assText[i + 1])

    if not state and curChar == '\\' and nextChar == 'N':
      # `\N` is a hard line break.
      result &= "\n"
      i += 2
    elif not state and curChar == '\\' and nextChar in {'n', 'h'}:
      # `\n` (soft break) and `\h` (non-breaking space) collapse to a space.
      result &= " "
      i += 2
    elif not state and curChar == '\\' and nextChar in {'{', '}'}:
      # libass reads `\{` and `\}` as literal braces, never as a block.
      result &= nextChar
      i += 2
    else:
      if not state:
        if curChar == '{' and i < lastClose:
          state = true
        else:
          result &= curChar
      elif curChar == '}':
        state = false
      i += 1
