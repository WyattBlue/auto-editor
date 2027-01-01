import std/strformat
import ../[av, ffmpeg, log]

proc avcodec_find_best_pix_fmt_of_list(pix_fmts: ptr UncheckedArray[AVPixelFormat],
    src_pix_fmt: AVPixelFormat, has_alpha: cint,
    loss_ptr: ptr cint): AVPixelFormat {.importc, header: "<libavcodec/avcodec.h>".}

proc chooseEncodeFormat*(codec: ptr AVCodec, source: AVPixelFormat,
    video: VideoSettings): tuple[format: AVPixelFormat, range: cint] =
  ## The format to give `codec` frames in: the one `video` names, else the
  ## nearest it takes to `source`. `range` is the AVColorRange to convert
  ## every frame to, or 0 to leave each as it comes. Errors if `codec` can't
  ## do what `video` asks for.
  let named = video.pixFmt != AV_PIX_FMT_NONE
  let pixFmts = codec.supportedPixFmts
  var format = if named: video.pixFmt else: source
  var colorRange = video.colorRange

  let twin = format.limitedTwin
  if twin != AV_PIX_FMT_NONE:
    if named:
      warning &"j pix_fmts are deprecated. Set: -pix_fmt {twin} -color_range pc instead."
      if colorRange == crSource:
        colorRange = crFull
    # The plain format takes either range, by its tag.
    if colorRange != crSource and (not named or pixFmts.holds(twin)):
      format = twin

  if not pixFmts.holds(format):
    # A format the user asked for by name must not be silently swapped.
    if named:
      error &"Encoder {codec.name} does not support pixel format: {format}"
    format = avcodec_find_best_pix_fmt_of_list(pixFmts, format, 0, nil)
    if format == AV_PIX_FMT_NONE:
      format = AV_PIX_FMT_YUV420P

  # Workaround ffmpeg listing bug
  if format == AV_PIX_FMT_YUV420P and codec.name == "prores_videotoolbox":
    format = AV_PIX_FMT_NV12

  if colorRange == crLimited and format.limitedTwin != AV_PIX_FMT_NONE:
    error &"Encoder {codec.name} only takes full-range video"
  (format, colorRange.ord.cint)
