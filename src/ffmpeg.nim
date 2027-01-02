import ./util/rational

type VaList* {.importc: "va_list", header: "<stdarg.h>", bycopy.} = object

proc vsnprintf*(s: cstring, n: csize_t, format: cstring, ap: VaList): cint {.importc,
    header: "<stdio.h>".}

proc av_mul_q(b, c: AVRational): AVRational {.importc, header: "<libavutil/rational.h>".}
proc av_div_q(b, c: AVRational): AVRational {.importc, header: "<libavutil/rational.h>".}
proc av_add_q(b, c: AVRational): AVRational {.importc, header: "<libavutil/rational.h>".}
proc av_sub_q(b, c: AVRational): AVRational {.importc, header: "<libavutil/rational.h>".}
proc av_q2d*(a: AVRational): cdouble {.importc, header: "<libavutil/rational.h>".}
proc av_d2q*(d: cdouble, max: cint): AVRational {.importc,
    header: "<libavutil/rational.h>".}
proc av_inv_q*(a: AVRational): AVRational {.importc, header: "<libavutil/rational.h>".}
proc av_parse_ratio(q: ptr AVRational, str: cstring, max, log_offset: cint,
    log_ctx: pointer): cint {.importc, header: "<libavutil/parseutils.h>".}
proc av_cmp_q(a, b: AVRational): cint {.importc, header: "<libavutil/rational.h>".}
proc av_reduce*(dst_num, dst_den: ptr cint, num, den, max: int64): cint {.importc,
    header: "<libavutil/rational.h>".}

func `+`*(a, b: AVRational): AVRational = av_add_q(a, b)
func `-`*(a, b: AVRational): AVRational = av_sub_q(a, b)
func `*`*(a, b: AVRational): AVRational = av_mul_q(a, b)
func `/`*(a, b: AVRational): AVRational = av_div_q(a, b)
func `~=`*(a, b: AVRational): bool = av_cmp_q(a, b) == 0

func `~=`*[T: int64 | int32 | int](a: AVRational, b: T): bool =
  a ~= AVRational(num: b.cint, den: 1)
func `*`*[T: int64 | int32](a: T, b: AVRational): AVRational =
  discard av_reduce(addr result.num, addr result.den, a.int64 * b.num.int64, b.den.int64,
      high(cint).int64)
func `/`*[T: int64 | int32](a: T, b: AVRational): AVRational =
  discard av_reduce(addr result.num, addr result.den, a.int64 * b.den.int64, b.num.int64,
      high(cint).int64)
converter toDouble*(r: AVRational): cdouble = av_q2d(r)

func toAVRational*(s: string): AVRational {.raises: [ValueError].} =
  if s.len == 0:
    raise newException(ValueError, "Empty string cannot be converted to AVRational")

  let ret = av_parse_ratio(addr result, s.cstring, cint(high(cint)), 0, nil)
  if ret < 0:
    raise newException(ValueError, "Failed to rational: " & s)
  if result.den == 0:
    raise newException(ValueError, "Rational cannot have a zero denominator: " & s)
  if result.num == 0:
    raise newException(ValueError, "Rational cannot be zero: " & s)

const maxFrameRate* = 1000

func parseFrameRate*(s: string): AVRational {.raises: [ValueError].} =
  case s
  of "ntsc": AVRational(num: 30000, den: 1001)
  of "ntsc_film": AVRational(num: 24000, den: 1001)
  of "pal": AVRational(num: 25, den: 1)
  of "film": AVRational(num: 24, den: 1)
  else:
    let rate = toAVRational(s)
    # A negative rate gives negative frame counts.
    if (rate.num < 0) != (rate.den < 0):
      raise newException(ValueError, "Frame rate cannot be negative: " & s)
    # Analysis works a frame at a time: its cost grows with the rate, and
    # past the sample rate a frame holds no audio to measure.
    if rate.float64 > maxFrameRate:
      raise newException(ValueError,
        "Frame rate cannot be above " & $maxFrameRate & ": " & s)
    rate

type
  AVMediaType* = cint
  AVDiscard* = cint
  AVCodecID* = cint
  AVColorRange* = cint
  AVColorPrimaries* = cint
  AVColorTransferCharacteristic* = cint
  AVColorSpace* = cint
  AVPixelFormat* = distinct cint
  AVComponentDescriptor* {.importc, header: "<libavutil/pixdesc.h>".} = object
    plane*, step*, offset*, shift*, depth*: cint
  AVPixFmtDescriptor* {.importc, header: "<libavutil/pixdesc.h>".} = object
    nb_components*: uint8
    log2_chroma_w*, log2_chroma_h*: uint8
    flags*: uint64
    comp*: array[4, AVComponentDescriptor]

proc av_get_pix_fmt_name(pix_fmt: AVPixelFormat): cstring {.importc,
    header: "<libavutil/pixdesc.h>".}
proc av_get_pix_fmt*(name: cstring): AVPixelFormat {.importc,
    header: "<libavutil/pixdesc.h>".}

func `==`*(x, y: AVPixelFormat): bool {.borrow.}
func `$`*(pix_fmt: AVPixelFormat): string = $av_get_pix_fmt_name(pix_fmt)

const AV_PIX_FMT_NONE* = AVPixelFormat(-1)
const AV_PIX_FMT_YUV420P* = AVPixelFormat(0)
const AV_PIX_FMT_RGB24* = AVPixelFormat(2)
const AV_PIX_FMT_YUV422P* = AVPixelFormat(4)
const AV_PIX_FMT_YUV444P* = AVPixelFormat(5)
const AV_PIX_FMT_YUVJ420P* = AVPixelFormat(12)
const AV_PIX_FMT_YUVJ422P* = AVPixelFormat(13)
const AV_PIX_FMT_YUVJ444P* = AVPixelFormat(14)
const AV_PIX_FMT_RGB8* = AVPixelFormat(20)
const AV_PIX_FMT_NV12* = AVPixelFormat(23)
const AV_PIX_FMT_RGBA* = AVPixelFormat(26)
const AV_PIX_FMT_GRAY8* = AVPixelFormat(8)

proc av_pix_fmt_desc_get*(pix_fmt: AVPixelFormat): ptr AVPixFmtDescriptor {.importc,
    header: "<libavutil/pixdesc.h>".}

const AV_PIX_FMT_FLAG_PAL* = 1'u64 shl 1
const AV_PIX_FMT_FLAG_BITSTREAM* = 1'u64 shl 2
const AV_PIX_FMT_FLAG_PLANAR* = 1'u64 shl 4
const AV_PIX_FMT_FLAG_RGB* = 1'u64 shl 5
const AV_PIX_FMT_FLAG_ALPHA* = 1'u64 shl 7

func limitedTwin*(format: AVPixelFormat): AVPixelFormat =
  ## The format with a full-range one's planes, which leaves the range to
  ## `color_range`, or none for any other format.
  if format == AV_PIX_FMT_YUVJ420P: AV_PIX_FMT_YUV420P
  elif format == AV_PIX_FMT_YUVJ422P: AV_PIX_FMT_YUV422P
  elif format == AV_PIX_FMT_YUVJ444P: AV_PIX_FMT_YUV444P
  else: AV_PIX_FMT_NONE

func isRgb*(pix_fmt: AVPixelFormat): bool =
  ## True for RGB pixel formats (rgb24, bgr0, gbrp, ...) as opposed to YUV and gray.
  let d = av_pix_fmt_desc_get(pix_fmt)
  d != nil and (d.flags and AV_PIX_FMT_FLAG_RGB) != 0'u64

func isBitstream*(pix_fmt: AVPixelFormat): bool =
  ## True for formats packing several pixels per byte (monob, monow, rgb4, ...).
  let d = av_pix_fmt_desc_get(pix_fmt)
  d != nil and (d.flags and AV_PIX_FMT_FLAG_BITSTREAM) != 0'u64

func hasAlpha*(pix_fmt: AVPixelFormat): bool =
  ## True if the pixel format carries an alpha channel (e.g. rgba, yuva420p).
  let d = av_pix_fmt_desc_get(pix_fmt)
  d != nil and (d.flags and AV_PIX_FMT_FLAG_ALPHA) != 0'u64

type
  AVDictionary* {.importc, header: "<libavutil/dict.h>".} = object
  AVDictionaryEntry* {.importc, completeStruct, header: "<libavutil/dict.h>".} = object
    key*: cstring
    value*: cstring

  AVChannelLayout* {.importc, completeStruct,
      header: "<libavutil/channel_layout.h>".} = object
    order*: cint
    nb_channels*: cint
    u_mask: uint64
    opaque: pointer

  AVCodecTag* {.importc, header: "<libavformat/avformat.h>".} = object

  AVIOContext* {.importc, header: "<libavformat/avio.h>".} = object
    seekable*: cint
    min_packet_size*: cint

  AVOutputFormat* {.importc, header: "<libavformat/avformat.h>".} = object
    name*: cstring
    long_name: cstring
    mime_type: cstring
    extensions*: cstring
    audio_codec*: AVCodecID
    video_codec*: AVCodecID
    subtitle_codec*: AVCodecID
    flags*: cint
    codec_tag*: ptr ptr AVCodecTag

  AVInputFormat* {.importc, header: "<libavformat/avformat.h>".} = object
    name*: cstring

  AVChapter* {.importc, header: "<libavformat/avformat.h>".} = object
    id*: int64
    time_base*: AVRational
    start*, `end`*: int64
    metadata*: ptr AVDictionary

  AVFormatContext* {.importc, header: "<libavformat/avformat.h>".} = object
    av_class*: pointer
    iformat*: ptr AVInputFormat
    oformat*: ptr AVOutputFormat
    priv_data*: pointer
    pb*: pointer # ptr AVIOContext
    ctx_flags*: cint
    nb_streams*: cuint
    streams*: ptr UncheckedArray[ptr AVStream]
    filename*: array[1024, char]
    url*: cstring
    start_time*: int64
    duration*: int64
    bit_rate*: int64
    packet_size*: cuint
    max_delay*: cint
    flags*: cint
    probesize: int64
    max_analyze_duration: int64
    metadata*: ptr AVDictionary
    max_interleave_delta*: int64
    nb_chapters*: cuint
    chapters*: ptr UncheckedArray[ptr AVChapter]

  AVPacket* {.importc, completeStruct, header: "<libavcodec/packet.h>".} = object
    buf*: pointer
    pts*: int64
    dts*: int64
    data*: ptr uint8
    size*: cint
    stream_index*: cint
    flags*: cint
    side_data: pointer
    side_data_elems: cint
    duration*: int64
    pos: int64
    opaque: pointer
    opaque_ref: pointer
    time_base*: AVRational

  AVPacketSideData* {.importc, completeStruct, header: "<libavcodec/packet.h>".} = object
    data*: ptr uint8
    size*: csize_t
    `type`*: cint

  AVStream* {.importc, header: "<libavformat/avformat.h>".} = object
    index*: cint
    codecpar*: ptr AVCodecParameters
    time_base*: AVRational
    start_time*: int64
    duration*: int64
    sample_aspect_ratio*: AVRational
    metadata*: ptr AVDictionary
    avg_frame_rate*: AVRational
    nb_frames*: int64
    attached_pic*: AVPacket
    disposition*: cint
    discardLevel* {.importc: "discard".}: AVDiscard

  AVCodec* {.importc, header: "<libavcodec/codec.h>".} = object
    name*: cstring
    `type`*: AVMediaType
    id*: AVCodecID

  AVCodecParameters* {.importc, header: "<libavcodec/avcodec.h>".} = object
    codec_type*: AVMediaType
    codec_id*: AVCodecID
    codec_tag*: cuint
    extradata*: ptr uint8
    extradata_size*: cint
    coded_side_data*: ptr AVPacketSideData
    nb_coded_side_data*: cint
    format*: cint
    bit_rate*: int64
    bits_per_coded_sample*: cint
    bits_per_raw_sample*: cint
    profile*: cint
    level*: cint
    width*, height*: cint
    sample_aspect_ratio*: AVRational
    field_order*: cint
    color_range*: AVColorRange
    color_primaries*: AVColorPrimaries
    color_trc*: AVColorTransferCharacteristic
    color_space*: AVColorSpace
    chroma_location*: cint
    video_delay*: cint
    ch_layout*: AVChannelLayout
    sample_rate*: cint
    seek_preroll*: cint

  AVCodecConfig* {.importc: "enum AVCodecConfig", header: "<libavcodec/codec.h>".} = enum
    AV_CODEC_CONFIG_PIX_FORMAT,
    AV_CODEC_CONFIG_FRAME_RATE,
    AV_CODEC_CONFIG_SAMPLE_RATE,
    AV_CODEC_CONFIG_SAMPLE_FORMAT,
    AV_CODEC_CONFIG_CHANNEL_LAYOUT,
    AV_CODEC_CONFIG_COLOR_RANGE,
    AV_CODEC_CONFIG_COLOR_SPACE

  AVSampleFormat* {.importc: "enum AVSampleFormat",
      header: "<libavutil/samplefmt.h>".} = enum
    AV_SAMPLE_FMT_NONE = -1,
    AV_SAMPLE_FMT_U8,
    AV_SAMPLE_FMT_S16,
    AV_SAMPLE_FMT_S32,
    AV_SAMPLE_FMT_FLT,
    AV_SAMPLE_FMT_DBL,
    AV_SAMPLE_FMT_U8P,
    AV_SAMPLE_FMT_S16P,
    AV_SAMPLE_FMT_S32P,
    AV_SAMPLE_FMT_FLTP,
    AV_SAMPLE_FMT_DBLP,
    AV_SAMPLE_FMT_S64,
    AV_SAMPLE_FMT_S64P

  AVCodecContext* {.importc, header: "<libavcodec/avcodec.h>".} = object
    av_class*: pointer
    log_level_offset*: cint
    codec_type*: AVMediaType
    codec*: ptr AVCodec
    codec_id*: AVCodecID
    codec_tag*: cuint
    priv_data*: pointer
    internal: pointer
    opaque*: pointer
    bit_rate*: int64
    bit_rate_tolerance*: cint
    global_quality*: cint
    compression_level*: cint
    flags*: cint
    flags2*: cint
    extradata*: ptr uint8
    extradata_size*: cint
    time_base*: AVRational
    delay*: cint
    width*, height*: cint
    coded_width*, coded_height*: cint
    ch_layout*: AVChannelLayout
    gop_size*: cint
    frame_size*: cint
    framerate*: AVRational
    pix_fmt*: AVPixelFormat
    sample_rate*: cint
    sample_fmt*: AVSampleFormat
    sample_aspect_ratio*: AVRational
    thread_type*: cint
    thread_count*: cint
    color_range*: AVColorRange
    color_primaries*: AVColorPrimaries
    color_trc*: AVColorTransferCharacteristic
    colorspace*: AVColorSpace
    chroma_sample_location*: cint
    max_b_frames*: cint
    profile*: cint
    strict_std_compliance*: cint
    subtitle_header*: ptr uint8
    subtitle_header_size*: cint
    pkt_timebase*: AVRational
    skip_frame*: AVDiscard
    seek_preroll*: cint
    # ... other fields omitted for brevity

proc `==`*(a: AVSampleFormat, b: cint): bool = cint(ord(a)) == b
proc `==`*(a: cint, b: AVSampleFormat): bool = a == cint(ord(b))

const
  AVMEDIA_TYPE_UNKNOWN* = AVMediaType(-1)
  AVMEDIA_TYPE_VIDEO* = AVMediaType(0)
  AVMEDIA_TYPE_AUDIO* = AVMediaType(1)
  AVMEDIA_TYPE_DATA* = AVMediaType(2)
  AVMEDIA_TYPE_SUBTITLE* = AVMediaType(3)
  AVMEDIA_TYPE_ATTACHMENT* = AVMediaType(4)
  AVDISCARD_DEFAULT* = AVDiscard(0)
  AVDISCARD_NONREF* = AVDiscard(8)       # Discard frames no other frame references
  AVDISCARD_ALL* = AVDiscard(48)         # Discard all packets for the stream
  AVFMT_GLOBALHEADER* = 0x0040
  AVFMT_VARIABLE_FPS* = 0x0400
  AV_CODEC_FLAG_FRAME_DURATION* = 256 # 1 << 8
  AV_CODEC_FLAG_GLOBAL_HEADER* = 4194304 # 1 << 22
  AV_TIME_BASE* = 1000000
  AV_NOPTS_VALUE* = -9223372036854775807'i64 - 1
  FF_THREAD_FRAME* = 1
  FF_THREAD_SLICE* = 2
  AV_CODEC_FLAG2_FAST* = 1
  AV_LOG_QUIET* = -8                     # Print no output
  AV_LOG_PANIC* = 0                      # Something went really wrong
  AV_LOG_FATAL* = 8                      # Something went wrong and recovery is not possible
  AV_LOG_ERROR* = 16                     # Something went wrong and cannot losslessly be recovered
  AV_LOG_WARNING* = 24                   # Something somehow does not look correct
  AV_LOG_INFO* = 32                      # Standard information
  AV_LOG_VERBOSE* = 40                   # Detailed information
  AV_LOG_DEBUG* = 48                     # Stuff which is only useful for libav* developers
  AV_LOG_TRACE* = 56                     # Extremely verbose debugging

proc av_log_set_level*(level: cint) {.importc, header: "<libavutil/log.h>".}

type
  ConstCString* {.importc: "const char*", nodecl.} = cstring
  AVLogCallback* =
    proc(avcl: pointer, level: cint, fmt: ConstCString, vl: VaList) {.cdecl.}
  AVDeviceInfo* {.importc, header: "<libavdevice/avdevice.h>", bycopy.} = object
    device_name*: cstring
    device_description*: cstring
    media_types*: ptr UncheckedArray[AVMediaType]
    nb_media_types*: cint
  AVDeviceInfoList* {.importc, header: "<libavdevice/avdevice.h>", bycopy.} = object
    devices*: ptr UncheckedArray[ptr AVDeviceInfo]
    nb_devices*: cint
    default_device*: cint

proc av_log_set_callback*(callback: AVLogCallback) {.importc,
    header: "<libavutil/log.h>".}
proc av_log_default_callback*(avcl: pointer, level: cint, fmt: ConstCString,
    vl: VaList) {.cdecl, importc, header: "<libavutil/log.h>".}
proc avformat_open_input*(ps: ptr ptr AVFormatContext, filename: cstring, fmt,
    options: pointer): cint {.importc, header: "<libavformat/avformat.h>".}
proc av_find_input_format*(short_name: cstring): pointer {.importc,
    header: "<libavformat/avformat.h>".}

proc avdevice_register_all*() {.importc, header: "<libavdevice/avdevice.h>".}
proc avdevice_list_input_sources*(device: pointer, device_name: cstring,
    device_options: pointer, device_list: ptr ptr AVDeviceInfoList): cint {.importc,
    header: "<libavdevice/avdevice.h>".}
proc avdevice_free_list_devices*(device_list: ptr ptr AVDeviceInfoList) {.importc,
    header: "<libavdevice/avdevice.h>".}
proc avformat_find_stream_info*(ic: ptr AVFormatContext,
    options: pointer): cint {.importc, header: "<libavformat/avformat.h>".}
proc avformat_close_input*(s: ptr ptr AVFormatContext) {.importc,
    header: "<libavformat/avformat.h>".}
proc avcodec_parameters_to_context*(codec_ctx: ptr AVCodecContext,
    par: ptr AVCodecParameters): cint {.importc, header: "<libavcodec/avcodec.h>".}
proc avcodec_parameters_alloc*(): ptr AVCodecParameters {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_parameters_free*(par: ptr ptr AVCodecParameters) {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_alloc_context3*(codec: pointer): ptr AVCodecContext {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_free_context*(avctx: ptr ptr AVCodecContext) {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_get_name*(id: AVCodecID): cstring {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avformat_query_codec*(ofmt: ptr AVOutputFormat, codec_id: AVCodecID,
    std_compliance: cint): cint {.importc, header: "<libavformat/avformat.h>".}
proc av_codec_get_tag2*(tags: ptr ptr AVCodecTag, id: AVCodecID,
    tag: ptr cuint): cint {.importc, header: "<libavformat/avformat.h>".}
proc av_codec_iterate*(opaque: ptr pointer): ptr AVCodec {.importc,
    header: "<libavcodec/avcodec.h>".}
proc av_codec_is_encoder*(codec: ptr AVCodec): cint {.importc,
    header: "<libavcodec/codec.h>".}
proc av_codec_is_decoder*(codec: ptr AVCodec): cint {.importc,
    header: "<libavcodec/codec.h>".}
proc avcodec_get_supported_config*(avctx: ptr AVCodecContext, codec: ptr AVCodec,
    config: AVCodecConfig, flags: cuint, out_configs: ptr pointer,
    out_num_configs: ptr cint): cint {.importc, header: "<libavcodec/avcodec.h>".}

const FF_COMPLIANCE_STRICT*: cint = 1
const FF_COMPLIANCE_NORMAL*: cint = 0
const FF_COMPLIANCE_EXPERIMENTAL*: cint = -2

# https://www.ffmpeg.org/doxygen/7.0/group__lavu__dict.html#gae67f143237b2cb2936c9b147aa6dfde3
proc av_dict_get*(m: ptr AVDictionary, key: cstring,
    prev: ptr AVDictionaryEntry, flags: cint): ptr AVDictionaryEntry {.importc,
    header: "<libavutil/dict.h>".}

proc av_dict_set*(pm: ptr ptr AVDictionary, key: cstring, value: cstring,
                  flags: cint): cint {.importc, header: "<libavutil/dict.h>".}
proc av_dict_copy*(dst: ptr ptr AVDictionary, src: ptr AVDictionary,
    flags: cint): cint {.importc, header: "<libavutil/dict.h>".}
proc av_dict_free*(m: ptr ptr AVDictionary) {.importc,
    header: "<libavutil/dict.h>".}

proc av_channel_layout_describe*(ch_layout: ptr AVChannelLayout, buf: cstring,
    buf_size: csize_t): cint {.importc, header: "<libavutil/channel_layout.h>".}
func av_channel_layout_index_from_string*(ch_layout: ptr AVChannelLayout,
    name: cstring): cint {.importc, header: "<libavutil/channel_layout.h>",
    raises: [].}

proc av_channel_layout_default*(ch_layout: ptr AVChannelLayout,
    nb_channels: cint) {.importc, header: "<libavutil/channel_layout.h>",
    raises: [].}
proc av_channel_layout_channel_from_index*(channel_layout: ptr AVChannelLayout,
    idx: cuint): cint {.importc, header: "<libavutil/channel_layout.h>".}
proc av_channel_name*(buf: cstring, buf_size: csize_t, channel: cint): cint {.importc,
    header: "<libavutil/channel_layout.h>".}
proc av_channel_layout_from_string*(channel_layout: ptr AVChannelLayout,
    char: cstring): cint {.importc, header: "<libavutil/channel_layout.h>".}
proc av_channel_layout_copy*(dst, src: ptr AVChannelLayout): cint {.importc,
    header: "<libavutil/channel_layout.h>".}
proc av_channel_layout_compare*(chl, chl1: ptr AVChannelLayout): cint {.importc,
    header: "<libavutil/channel_layout.h>".}
proc av_channel_layout_uninit(channel_layout: ptr AVChannelLayout) {.importc,
    header: "<libavutil/channel_layout.h>".}

# A custom-order layout owns its channel map, so a layout is moved, never
# copied: copy one with av_channel_layout_copy, which can fail.
proc `=destroy`*(layout: AVChannelLayout) =
  # uninit frees the map and zeroes what it's given, here the dead layout.
  av_channel_layout_uninit(addr layout)

proc `=wasMoved`*(layout: var AVChannelLayout) =
  # All zero is AV_CHANNEL_ORDER_UNSPEC with no map, which uninit leaves be.
  zeroMem(addr layout, sizeof(AVChannelLayout))

proc `=copy`*(dest: var AVChannelLayout, src: AVChannelLayout) {.error.}
proc `=dup`*(src: AVChannelLayout): AVChannelLayout {.error.}

func `$`*(layout: ptr AVChannelLayout): string =
  const bufSize: csize_t = 256
  var buffer = newString(bufSize)
  let ret = av_channel_layout_describe(layout, buffer.cstring, bufSize)
  if ret > 0:
    let actualLen = buffer.find('\0')
    if actualLen >= 0:
      result = buffer[0..<actualLen]
    else:
      result = buffer
  else:
    result = "unknown"

template `$`*(layout: AVChannelLayout): string = $(addr layout)
func `$`*(layout: ref AVChannelLayout): string = $(addr layout[])


type
  # https://ffmpeg.org/doxygen/8.0/structAVFrame.html
  # Not a `completeStruct`: fields are added to the end between versions
  # (`alpha_mode`), and its size is the header's to say.
  AVFrame* {.importc, header: "<libavutil/frame.h>".} = object
    data*: array[8, ptr uint8]
    linesize*: array[8, cint]
    extended_data*: ptr ptr uint8
    width*, height*: cint
    nb_samples*: cint
    format*: cint
    pict_type*: AVPictureType
    sample_aspect_ratio*: AVRational
    pts*: int64
    pkt_dts: int64
    time_base*: AVRational
    quality*: cint
    opaque: pointer
    repeat_pict: cint
    sample_rate*: cint
    buf*: array[8, pointer]
    extended_buf: ptr pointer
    nb_extended_buf: cint
    side_data: ptr pointer
    nb_side_data: cint
    flags*: cint
    color_range*: AVColorRange
    color_primaries*: AVColorPrimaries
    color_trc*: AVColorTransferCharacteristic
    colorspace*: AVColorSpace
    chroma_location: AVChromaLocation
    best_effort_timestamp*: int64
    metadata*: ptr AVDictionary
    decode_error_flags*: cint
    hw_frames_ctx: pointer
    opaque_ref: pointer
    crop_top*, crop_bottom*, crop_left*, crop_right*: csize_t
    private_ref: pointer
    ch_layout*: AVChannelLayout
    duration*: int64

  AVPictureType* {.importc: "enum AVPictureType",
      header: "<libavutil/avutil.h>", size: sizeof(cint).} = enum
    AV_PICTURE_TYPE_NONE = 0,
    AV_PICTURE_TYPE_I,
    AV_PICTURE_TYPE_P,
    AV_PICTURE_TYPE_B,
    AV_PICTURE_TYPE_S,
    AV_PICTURE_TYPE_SI,
    AV_PICTURE_TYPE_SP,
    AV_PICTURE_TYPE_BI

  AVChromaLocation {.importc: "enum AVChromaLocation",
      header: "<libavutil/avutil.h>", size: sizeof(cint).} = enum
    AVCHROMA_LOC_UNSPECIFIED = 0,
    AVCHROMA_LOC_LEFT,
    AVCHROMA_LOC_CENTER,
    AVCHROMA_LOC_TOPLEFT,
    AVCHROMA_LOC_TOP,
    AVCHROMA_LOC_BOTTOMLEFT,
    AVCHROMA_LOC_BOTTOM

proc av_packet_alloc*(): ptr AVPacket {.importc, header: "<libavcodec/packet.h>".}
proc av_packet_clone*(src: ptr AVPacket): ptr AVPacket {.importc,
    header: "<libavcodec/packet.h>".}
proc av_new_packet*(pkt: ptr AVPacket, size: cint): cint {.importc,
    header: "<libavcodec/packet.h>".}
proc av_packet_free*(pkt: ptr ptr AVPacket) {.importc, header: "<libavcodec/packet.h>".}
proc av_packet_unref*(pkt: ptr AVPacket) {.importc.}
proc av_packet_ref*(dst, src: ptr AVPacket): cint {.importc,
    header: "<libavcodec/packet.h>".}
proc av_packet_move_ref*(dst, src: ptr AVPacket) {.importc,
    header: "<libavcodec/packet.h>".}
proc av_get_bits_per_sample*(codec_id: AVCodecID): cint {.importc,
    header: "<libavcodec/avcodec.h>".}
let AV_PKT_DATA_DISPLAYMATRIX* {.importc, header: "<libavcodec/packet.h>".}: cint
let AV_PKT_DATA_NEW_EXTRADATA* {.importc, header: "<libavcodec/packet.h>".}: cint
proc av_packet_new_side_data*(pkt: ptr AVPacket, kind: cint,
  size: csize_t): ptr uint8 {.importc, header: "<libavcodec/packet.h>".}
proc av_display_rotation_get*(matrix: ptr int32): cdouble {.importc,
    header: "<libavutil/display.h>".}
proc av_packet_side_data_get*(sd: ptr AVPacketSideData, nb_sd: cint,
    `type`: cint): ptr AVPacketSideData {.importc, header: "<libavcodec/packet.h>".}
proc av_packet_side_data_new*(psd: ptr ptr AVPacketSideData, pnb_sd: ptr cint,
    `type`: cint, size: csize_t, flags: cint): ptr AVPacketSideData {.importc,
    header: "<libavcodec/packet.h>".}
proc avcodec_send_packet*(avctx: ptr AVCodecContext,
    avpkt: ptr AVPacket): cint {.importc, header: "<libavcodec/avcodec.h>".}
proc avcodec_receive_frame*(avctx: ptr AVCodecContext,
    frame: ptr AVFrame): cint {.importc, header: "<libavcodec/avcodec.h>".}
proc av_read_frame*(s: ptr AVFormatContext, pkt: ptr AVPacket): cint {.importc.}
proc av_guess_sample_aspect_ratio*(format: ptr AVFormatContext,
    stream: ptr AVStream, frame: ptr AVFrame): AVRational {.importc,
    header: "<libavformat/avformat.h>".}
proc av_frame_alloc*(): ptr AVFrame {.importc, header: "<libavutil/frame.h>".}
proc av_frame_free*(frame: ptr ptr AVFrame) {.importc,
    header: "<libavutil/frame.h>".}
proc av_frame_unref*(frame: ptr AVFrame) {.importc,
    header: "<libavutil/frame.h>".}
proc av_frame_get_buffer*(frame: ptr AVFrame, align: cint): cint {.importc,
    header: "<libavutil/frame.h>".}
proc av_frame_make_writable*(frame: ptr AVFrame): cint {.importc,
    header: "<libavutil/frame.h>".}
proc av_frame_clone*(src: ptr AVFrame): ptr AVFrame {.importc,
    header: "<libavutil/frame.h>".}
proc av_frame_move_ref*(dst, src: ptr AVFrame) {.importc,
    header: "<libavutil/frame.h>".}
proc av_frame_apply_cropping*(frame: ptr AVFrame, flags: cint): cint {.importc,
    header: "<libavutil/frame.h>".}

const AV_FRAME_CROP_UNALIGNED* = 1.cint

type
  AVTXContext* {.importc, header: "<libavutil/tx.h>", incompleteStruct.} = object
  AVComplexFloat* {.importc, header: "<libavutil/tx.h>".} = object
    re*, im*: cfloat
  # Not `int`: on wasm32 that's C's int, and av_tx_fn's is ptrdiff_t (long).
  ptrdiff_t* {.importc, header: "<stddef.h>".} = int
  av_tx_fn* = proc(s: ptr AVTXContext, output, input: pointer,
    stride: ptrdiff_t) {.cdecl.}

const
  AV_TX_FLOAT_RDFT* = 6.cint
  AV_TX_UNALIGNED* = 2'u64

proc av_tx_init*(ctx: ptr ptr AVTXContext, tx: ptr av_tx_fn, `type`: cint,
    inv, len: cint, scale: pointer, flags: uint64): cint {.importc,
    header: "<libavutil/tx.h>".}
proc av_tx_uninit*(ctx: ptr ptr AVTXContext) {.importc, header: "<libavutil/tx.h>".}
proc avcodec_find_decoder*(codec_id: AVCodecID): ptr AVCodec {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_find_decoder_by_name*(name: cstring): ptr AVCodec {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_open2*(avctx: ptr AVCodecContext, codec: ptr AVCodec,
    options: ptr ptr AVDictionary): cint {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_flush_buffers*(avctx: ptr AVCodecContext) {.importc,
    header: "<libavcodec/avcodec.h>".}

# Hardware device probing
type AVBufferRef* {.importc, header: "<libavutil/buffer.h>".} = object
type AVHWDeviceType* {.importc: "enum AVHWDeviceType",
    header: "<libavutil/hwcontext.h>".} = enum
  AV_HWDEVICE_TYPE_NONE

proc av_hwdevice_ctx_create*(device_ctx: ptr ptr AVBufferRef, t: AVHWDeviceType,
    device: cstring, opts: ptr AVDictionary, flags: cint): cint {.importc,
    header: "<libavutil/hwcontext.h>".}
proc av_buffer_unref*(buf: ptr ptr AVBufferRef) {.importc,
    header: "<libavutil/buffer.h>".}
proc av_buffer_create*(data: ptr uint8, size: csize_t,
    free: proc (opaque: pointer, data: ptr uint8) {.cdecl.}, opaque: pointer,
    flags: cint): ptr AVBufferRef {.importc, header: "<libavutil/buffer.h>".}

type AVCodecHWConfig* {.importc, header: "<libavcodec/avcodec.h>".} = object
  pix_fmt*: AVPixelFormat
  methods*: cint
  device_type*: AVHWDeviceType

proc avcodec_get_hw_config*(codec: ptr AVCodec,
    index: cint): ptr AVCodecHWConfig {.importc, header: "<libavcodec/avcodec.h>".}

# Error
template MKTAG*(a, b, c, d: static[char]): cint =
  cast[cint]((a.uint32) or (b.uint32 shl 8) or (c.uint32 shl 16) or (d.uint32 shl 24))

func AVERROR*(e: cint): cint {.inline.} = (-e)
const AVERROR_EOF* = AVERROR(MKTAG('E', 'O', 'F', ' '))
let EAGAIN {.importc: "EAGAIN", header: "<errno.h>".}: cint
let AVERROR_EAGAIN* = AVERROR(EAGAIN)
let ENOENT* {.importc: "ENOENT", header: "<errno.h>".}: cint
let ENOMEM* {.importc: "ENOMEM", header: "<errno.h>".}: cint
let AVERROR_INVALIDDATA* {.importc: "AVERROR_INVALIDDATA",
    header: "<libavutil/error.h>".}: cint

const AV_ERROR_MAX_STRING_SIZE* = 64

proc av_make_error_string*(errbuf: cstring, errbuf_size: csize_t,
    errnum: cint): cstring {.importc, header: "<libavutil/error.h>".}

proc av_err2str*(errnum: cint): string =
  var errbuf = newString(AV_ERROR_MAX_STRING_SIZE)
  discard av_make_error_string(errbuf.cstring, AV_ERROR_MAX_STRING_SIZE.csize_t, errnum)
  errbuf.setLen(errbuf.cstring.len)
  return errbuf

type AVAudioFifo* {.importc, header: "<libavutil/audio_fifo.h>".} = object

proc av_audio_fifo_alloc*(sample_fmt: AVSampleFormat, channels: cint,
    nb_samples: cint): ptr AVAudioFifo {.importc, header: "<libavutil/audio_fifo.h>".}
proc av_audio_fifo_free*(af: ptr AVAudioFifo) {.importc.}
proc av_audio_fifo_write*(af: ptr AVAudioFifo, data: pointer,
    nb_samples: cint): cint {.importc, header: "<libavutil/audio_fifo.h>".}
proc av_audio_fifo_read*(af: ptr AVAudioFifo, data: pointer,
    nb_samples: cint): cint {.importc, header: "<libavutil/audio_fifo.h>".}
proc av_audio_fifo_size*(af: ptr AVAudioFifo): cint {.importc.}

# Audio sample allocation and conversion utilities
proc av_samples_alloc*(audio_data: ptr ptr uint8, linesize: ptr cint, nb_channels,
    nb_samples: cint, sample_fmt: AVSampleFormat, align: cint): cint {.importc,
    header: "<libavutil/samplefmt.h>".}

proc av_strdup*(s: cstring): cstring {.importc, header: "<libavutil/mem.h>".}
proc av_free*(`ptr`: pointer) {.importc, header: "<libavutil/mem.h>".}
proc av_freep*(`ptr`: pointer) {.importc, header: "<libavutil/mem.h>".}
proc av_mallocz*(size: csize_t): pointer {.importc, header: "<libavutil/mem.h>".}
proc av_realloc_array*(`ptr`: pointer, nmemb, size: csize_t): pointer {.importc,
  header: "<libavutil/mem.h>".}

type SwrContext* {.importc, header: "<libswresample/swresample.h>".} = object

# SwrContext option setting
proc av_opt_set_int*(obj: pointer, name: cstring, val: int64,
    search_flags: cint): cint {.importc, header: "<libavutil/opt.h>".}
proc av_opt_set*(obj: pointer, name: cstring, val: cstring,
    search_flags: cint): cint {.importc, header: "<libavutil/opt.h>".}

# Subtitles
type
  AVSubtitleType* {.importc: "enum AVSubtitleType",
      header: "<libavcodec/avcodec.h>".} = enum
    SUBTITLE_NONE,
    SUBTITLE_BITMAP,
    SUBTITLE_TEXT,
    SUBTITLE_ASS

  AVSubtitleRect* {.importc, header: "<libavcodec/avcodec.h>".} = object
    x, y, w, h: cint
    nb_colors*: cint
    data: pointer
    linesize: array[4, cint]
    flags: cint
    `type`*: AVSubtitleType
    text*: cstring
    ass*: cstring

  AVSubtitle* {.importc, header: "<libavcodec/avcodec.h>".} = object
    format*: uint16
    start_display_time*: uint32 # relative to packet pts, in ms
    end_display_time*: uint32   # relative to packet pts, in ms
    num_rects*: cuint
    rects*: ptr UncheckedArray[ptr AVSubtitleRect]
    pts*: int64

proc avcodec_decode_subtitle2*(avctx: ptr AVCodecContext, sub: ptr AVSubtitle,
    got_sub_ptr: ptr cint, avpkt: ptr AVPacket): cint {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avsubtitle_free*(sub: ptr AVSubtitle) {.importc, header: "<libavcodec/avcodec.h>".}
proc avcodec_encode_subtitle*(avctx: ptr AVCodecContext, buf: ptr uint8,
    buf_size: cint, sub: ptr AVSubtitle): cint {.importc,
    header: "<libavcodec/avcodec.h>".}
proc av_get_sample_fmt_name*(sample_fmt: cint): cstring {.importc,
    header: "<libavutil/samplefmt.h>".}

let
  ID_NONE* {.importc: "AV_CODEC_ID_NONE", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_JPEG* {.importc: "AV_CODEC_ID_MJPEG", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_H264* {.importc: "AV_CODEC_ID_H264", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_PNG* {.importc: "AV_CODEC_ID_PNG", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_BMP* {.importc: "AV_CODEC_ID_BMP", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_TIFF* {.importc: "AV_CODEC_ID_TIFF", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_VP8* {.importc: "AV_CODEC_ID_VP8", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_VP9* {.importc: "AV_CODEC_ID_VP9", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_WEBP* {.importc: "AV_CODEC_ID_WEBP", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_HEVC* {.importc: "AV_CODEC_ID_HEVC", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_AV1* {.importc: "AV_CODEC_ID_AV1", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_PCM_S16LE* {.importc: "AV_CODEC_ID_PCM_S16LE", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_AAC* {.importc: "AV_CODEC_ID_AAC", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_MOV_TEXT* {.importc: "AV_CODEC_ID_MOV_TEXT", header: "<libavcodec/codec_id.h>".}: AVCodecID
  ID_ASS* {.importc: "AV_CODEC_ID_ASS", header: "<libavcodec/codec_id.h>".}: AVCodecID

const
  AVFMT_NOFILE* = 0x0001
  AVIO_FLAG_WRITE* = 2
  AV_DISPOSITION_ATTACHED_PIC* = 0x0400.cint

func isPCM*(id: AVCodecID): bool =
  let n = ord(id)
  return n >= 0x10000 and n < 0x11000

type AVProfile* {.importc, header: "<libavcodec/avcodec.h>".} = object
  profile*: cint
  name*: cstring

type AVCodecDescriptor* {.importc, header: "<libavcodec/avcodec.h>".} = object
  id*: AVCodecID
  `type`*: AVMediaType
  name: cstring
  long_name: cstring
  props*: cint
  mime_types: pointer
  profiles*: ptr AVProfile

proc avformat_alloc_output_context2*(ctx: ptr ptr AVFormatContext,
    oformat: pointer, format_name: cstring, filename: cstring): cint {.importc,
    header: "<libavformat/avformat.h>".}
proc avformat_new_stream*(s: ptr AVFormatContext,
    c: ptr AVCodec): ptr AVStream {.importc, header: "<libavformat/avformat.h>".}
proc avcodec_find_encoder*(id: AVCodecID): ptr AVCodec {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_find_encoder_by_name*(name: cstring): ptr AVCodec {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_descriptor_get_by_name*(name: cstring): ptr AVCodecDescriptor {.importc,
    header: "<libavcodec/avcodec.h>".}
const AV_CODEC_PROP_TEXT_SUB* = 1.cint shl 17 ## subtitles as text, not bitmaps

proc avcodec_descriptor_get*(id: AVCodecID): ptr AVCodecDescriptor {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_parameters_from_context*(par: ptr AVCodecParameters,
    codec: ptr AVCodecContext): cint {.importc, header: "<libavcodec/avcodec.h>".}
proc avcodec_parameters_copy*(dst, src: ptr AVCodecParameters): cint {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avio_open*(s: ptr pointer, filename: cstring, flags: cint): cint {.importc,
    header: "<libavformat/avio.h>".}
proc avio_closep*(s: ptr pointer): cint {.importc, header: "<libavformat/avio.h>".}
proc avformat_write_header*(s: ptr AVFormatContext, options: pointer): cint {.importc,
    header: "<libavformat/avformat.h>".}
proc av_write_trailer*(s: ptr AVFormatContext): cint {.importc,
    header: "<libavformat/avformat.h>".}
proc av_guess_format*(short_name, filename, mime_type: cstring): ptr AVOutputFormat {.importc,
    header: "<libavformat/avformat.h>", noSideEffect.}
proc avformat_free_context*(s: ptr AVFormatContext) {.importc,
    header: "<libavformat/avformat.h>".}
proc avcodec_send_frame*(avctx: ptr AVCodecContext, frame: ptr AVFrame): cint {.importc,
    header: "<libavcodec/avcodec.h>".}
proc avcodec_receive_packet*(avctx: ptr AVCodecContext,
    avpkt: ptr AVPacket): cint {.importc, header: "<libavcodec/avcodec.h>".}
proc av_interleaved_write_frame*(s: ptr AVFormatContext,
    pkt: ptr AVPacket): cint {.importc, header: "<libavformat/avformat.h>".}
proc av_packet_rescale_ts*(pkt: ptr AVPacket, tb_src: AVRational,
    tb_dst: AVRational) {.importc, header: "<libavcodec/packet.h>".}
proc av_rescale_q*(a: int64, bq, cq: AVRational): int64 {.importc,
    header: "<libavutil/mathematics.h>".}

type AVLumaCoefficients* {.importc, header: "<libavutil/csp.h>".} = object
  cr*, cg*, cb*: AVRational

proc av_csp_luma_coeffs_from_avcsp*(csp: AVColorSpace): ptr AVLumaCoefficients {.
    importc, header: "<libavutil/csp.h>".}

# Filters
type
  AVFilterGraph* {.importc, header: "<libavfilter/avfilter.h>".} = object
    filters*: ptr UncheckedArray[ptr AVFilterContext]
    nb_filters*: cuint
    scale_sws_opts*: cstring
    thread_type*: cint
    nb_threads*: cint

  AVFilterContext* {.importc, header: "<libavfilter/avfilter.h>".} = object
    filter*: ptr AVFilter
    name*: cstring
    input_pads*: pointer
    inputs*: ptr UncheckedArray[ptr AVFilterLink]
    nb_inputs*: cuint
    output_pads*: pointer
    outputs*: ptr UncheckedArray[ptr AVFilterLink]
    nb_outputs*: cuint
    graph*: ptr AVFilterGraph

  AVFilter* {.importc, completeStruct, header: "<libavfilter/avfilter.h>".} = object
    name*: cstring
    description: cstring
    inputs*: pointer
    outputs*: pointer
    priv_class: pointer
    flags*: cint

  AVFilterLink* {.importc, header: "<libavfilter/avfilter.h>".} = object
    src*: ptr AVFilterContext
    srcpad*: pointer
    dst*: ptr AVFilterContext
    dstpad*: pointer
    `type`*: AVMediaType
    w, h: cint
    sample_aspect_ratio*: AVRational
    sample_rate*: cint
    format*: cint
    time_base*: AVRational
    ch_layout*: AVChannelLayout

  AVFilterInOut* {.importc, header: "<libavfilter/avfilter.h>".} = object
    name*: cstring
    filter_ctx*: ptr AVFilterContext
    pad_idx*: cint
    next*: ptr AVFilterInOut

# Filter graph management
proc avfilter_graph_alloc*(): ptr AVFilterGraph {.importc,
    header: "<libavfilter/avfilter.h>".}
proc avfilter_graph_free*(graph: ptr ptr AVFilterGraph) {.importc,
    header: "<libavfilter/avfilter.h>".}
proc avfilter_graph_create_filter*(filt_ctx: ptr ptr AVFilterContext, filt: ptr AVFilter,
    name, args: cstring, opaque: pointer, graph_ctx: ptr AVFilterGraph): cint {.importc,
    header: "<libavfilter/avfilter.h>".}
proc avfilter_graph_parse_ptr*(graph: ptr AVFilterGraph, filters: cstring,
    inputs: ptr ptr AVFilterInOut, outputs: ptr ptr AVFilterInOut,
    log_ctx: pointer): cint {.importc, header: "<libavfilter/avfilter.h>".}
proc avfilter_graph_config*(graphctx: ptr AVFilterGraph,
    log_ctx: pointer): cint {.importc, header: "<libavfilter/avfilter.h>".}
proc avfilter_graph_send_command*(graph: ptr AVFilterGraph, target, cmd,
    arg: cstring, res: cstring, res_len: cint, flags: cint): cint {.importc,
    header: "<libavfilter/avfilter.h>".}
proc avfilter_link*(src: ptr AVFilterContext, srcpad: cuint, dst: ptr AVFilterContext,
    dstpad: cuint): cint {.importc, header: "<libavfilter/avfilter.h>".}
proc avfilter_get_by_name*(name: cstring): ptr AVFilter {.importc,
    header: "<libavfilter/avfilter.h>".}
proc av_filter_iterate*(opaque: ptr pointer): ptr AVFilter {.importc,
    header: "<libavfilter/avfilter.h>".}
proc avfilter_inout_alloc*(): ptr AVFilterInOut {.importc,
    header: "<libavfilter/avfilter.h>".}
proc avfilter_inout_free*(inout: ptr ptr AVFilterInOut) {.importc,
    header: "<libavfilter/avfilter.h>".}

# Buffer source/sink operations
proc av_buffersrc_write_frame*(ctx: ptr AVFilterContext,
    frame: ptr AVFrame): cint {.importc, header: "<libavfilter/buffersrc.h>".}
proc av_buffersrc_add_frame*(ctx: ptr AVFilterContext,
    frame: ptr AVFrame): cint {.importc, header: "<libavfilter/buffersrc.h>".}
proc av_buffersink_get_frame*(ctx: ptr AVFilterContext,
    frame: ptr AVFrame): cint {.importc, header: "<libavfilter/buffersink.h>".}
proc av_buffersink_get_time_base*(ctx: ptr AVFilterContext): AVRational {.
    importc, header: "<libavfilter/buffersink.h>".}
proc av_buffersink_set_frame_size*(ctx: ptr AVFilterContext,
    frame_size: cuint) {.importc, header: "<libavfilter/buffersink.h>".}
proc av_buffersink_get_frame_flags*(ctx: ptr AVFilterContext, frame: ptr AVFrame,
    flags: cint): cint {.importc, header: "<libavfilter/buffersink.h>".}

const AVSEEK_FLAG_BACKWARD* = 1
const AVSEEK_FLAG_BYTE* = 2
const AV_PKT_FLAG_KEY* = 0x0001
const AV_PKT_FLAG_DISCARD* = 0x0004
const AVINDEX_KEYFRAME* = 0x0001

proc av_seek_frame*(s: ptr AVFormatContext, stream_index: cint, timestamp: int64,
    flags: cint): cint {.importc, header: "<libavformat/avformat.h>".}
proc avformat_seek_file*(s: ptr AVFormatContext, stream_index: cint,
    min_ts, ts, max_ts: int64, flags: cint): cint {.importc,
    header: "<libavformat/avformat.h>".}

type AVIndexEntry* {.importc, header: "<libavformat/avformat.h>".} = object
  pos*: int64       # byte position in file
  timestamp*: int64 # timestamp in stream time_base units

proc avformat_index_get_entries_count*(st: ptr AVStream): cint {.importc,
    header: "<libavformat/avformat.h>".}
proc avformat_index_get_entry*(st: ptr AVStream, idx: cint): ptr AVIndexEntry {.importc,
    header: "<libavformat/avformat.h>".}

# Helper to check if entry is a keyframe using inline C
proc isKeyframe*(entry: ptr AVIndexEntry): bool {.inline.} =
  {.emit: "result = (`entry`->flags & AVINDEX_KEYFRAME) != 0;".}

type SwsContext* {.importc, header: "<libswscale/swscale.h>".} = object

proc sws_alloc_context*(): ptr SwsContext {.importc, header: "<libswscale/swscale.h>".}
proc sws_free_context*(swsContext: ptr ptr SwsContext) {.importc,
    header: "<libswscale/swscale.h>".}
proc sws_scale_frame*(c: ptr SwsContext, dst, src: ptr AVFrame): cint {.importc,
    header: "<libswscale/swscale.h>".}

func planeAs*[T](frame: ptr AVFrame, plane: int, t: typedesc[T]):
    ptr UncheckedArray[T] {.inline.} =
  ## An audio frame's plane as an array of `T`. Through `extended_data`:
  ## `data` holds only the first eight of a planar frame's channels.
  cast[ptr UncheckedArray[T]](
    cast[ptr UncheckedArray[ptr uint8]](frame.extended_data)[plane])

func planeRow*(frame: ptr AVFrame, plane, y: int): ptr UncheckedArray[uint8] {.inline.} =
  ## Row `y` of a picture's plane.
  cast[ptr UncheckedArray[uint8]](cast[int](frame.data[plane]) +
    y * frame.linesize[plane].int)

proc av_cpu_force_count*(count: cint) {.importc, header: "<libavutil/cpu.h>".}

type AVSHA* {.importc: "struct AVSHA", header: "<libavutil/sha.h>", incompleteStruct.} = object

proc av_sha_alloc*(): ptr AVSHA {.importc, header: "<libavutil/sha.h>".}
proc av_sha_init*(ctx: ptr AVSHA, bits: cint): cint {.importc, header: "<libavutil/sha.h>".}
proc av_sha_update*(ctx: ptr AVSHA, data: pointer, len: csize_t) {.importc,
    header: "<libavutil/sha.h>".}
proc av_sha_final*(ctx: ptr AVSHA, digest: pointer) {.importc, header: "<libavutil/sha.h>".}

type AVHMAC* {.importc, header: "<libavutil/hmac.h>", incompleteStruct.} = object

const AV_HMAC_SHA256* = cint(3) # enum AVHMACType: MD5, SHA1, SHA224, SHA256, ...

proc av_hmac_alloc*(kind: cint): ptr AVHMAC {.importc, header: "<libavutil/hmac.h>".}
proc av_hmac_free*(ctx: ptr AVHMAC) {.importc, header: "<libavutil/hmac.h>".}
proc av_hmac_calc*(ctx: ptr AVHMAC, data: pointer, len: cuint, key: pointer, keylen: cuint,
    output: pointer, outlen: cuint): cint {.importc, header: "<libavutil/hmac.h>".}
