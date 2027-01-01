import std/[envvars, options, os, strformat, tables, times]
import ./[action, cli, editexpr, ffmpeg]
import ./lib/[term, transitions]
import ./util/[color, rational, timecode]
when not defined(emscripten):
  import std/strutils
export editexpr, transitions

type
  AutoEditorError* = object of CatchableError
    ## Raised by `error`. The CLI prints it and exits; library callers
    ## catch it and keep running.

  LogHook* = proc (msg: string) {.nimcall, gcsafe, raises: [].}

  BarType* = enum
    modern, classic, ascii, machine, none
  ExportKind* = enum
    exAuto, exDefault, exClipSequence, exV1, exV2, exV3, exPremiere,
    exFinalCutPro, exResolve, exShotcut, exKdenlive, exPremiereOtio, exEdl
  ExportSpec* = object
    name*: string = "Auto-Editor Media Group"
    kind*: ExportKind = exAuto

func `$`*(kind: ExportKind): string {.raises: [].} =
  case kind
  of exAuto: ""
  of exDefault: "default"
  of exClipSequence: "clip-sequence"
  of exV1: "v1"
  of exV2: "v2"
  of exV3: "v3"
  of exPremiere: "premiere"
  of exFinalCutPro: "final-cut-pro"
  of exResolve: "resolve"
  of exShotcut: "shotcut"
  of exKdenlive: "kdenlive"
  of exPremiereOtio: "premiere-otio"
  of exEdl: "edl"

type
  NormKind* = enum
    nkNull, nkEbu, nkPeak
  Norm* = object
    case kind*: NormKind
    of nkNull:
      discard
    of nkEbu:
      i*: float32 # -70.0 to 5.0, default -24.0
      lra*: float32 # 1.0 to 50.0, default 7.0
      tp*: float32 # -9.0 to 0.0, default -2.0
      gain*: float32 # -99.0 to 99.0, default 0.0
    of nkPeak:
      t*: float32 # -99.0 to 0.0, default -8.0

func `==`*(a, b: Norm): bool {.raises: [].} =
  if a.kind != b.kind: return false
  case a.kind
  of nkNull: true
  of nkEbu: a.i == b.i and a.lra == b.lra and a.tp == b.tp and a.gain == b.gain
  of nkPeak: a.t == b.t

type LayerSpec* = object
  ## An overlay layer as the desktop app models it: a file composited over the
  ## edit between two output frames. Unlike `add:`, it isn't tied to a kind
  ## of section, so it's library-only, with no CLI syntax.
  path*: string
  start*: int64 # output frames, on the edit's timebase
  finish*: int64 = -1 # output frames; -1 runs to the end of the edit
  followCuts*: bool = true # read at the base's source offsets, skipping and
                           # speeding up with it, vs. play straight through
  effects*: string # atf-8 actions applied to this layer

type AddSpec* = object
  ## A "virtual" `add:` action: overlay an image/video onto the sections whose
  ## effects index matches `selector`. It does not become an atf-8 effect;
  ## conductor injects it as an overlay layer in the timeline. For `--when-*`,
  ## `selector` is the section's index (0 = silent, 1 = normal). For
  ## `--set-action`, `setActionRef` is the index into `setAction` and conductor
  ## fills in `selector` with the unique effects index assigned to that range.
  selector*: int
  setActionRef*: int = -1
  path*: string
  generator*: string # `add:confetti...`: the action painting a source-less
                     # layer, instead of a file to overlay. `path` is empty.
  xKf*, yKf*, scaleKf*: seq[float32] # placement ramps (len 1 = static), fed to pos
  effects*: string # actions chained after `add:` — applied to this overlay
                     # layer (not the base), as a comma-separated atf-8 string
  hasPos*: bool # whether x:y:scale were given (else origin, native size)
  followBase*: bool = true # mirror the base clip's offset (stay time-synced) vs.
                             # restart from frame 0 each kept section (logo/gif use)

type PlacedTransition* = object
  ## A transition an editor placed on a linear edit, in output frames; the
  ## alignment is 0 start, 1 center, 2 end at `at`. Video goes on the first
  ## video track, audio on every audio track. A kind that doesn't belong on
  ## its track is placed as a dissolve.
  at*, dur*: int64
  align*: int
  video*: bool
  kind*: TransitionKind
  easeIn*, easeOut*: float32 = defaultEase

type
  ScaleAlgo* = enum
    saBicubic = "bicubic"
    saNeighbor = "neighbor"
    saBilinear = "bilinear"
    saBicublin = "bicublin"
    saArea = "area"
    saGauss = "gauss"
    saSinc = "sinc"
    saLanczos = "lanczos"
    saSpline = "spline"
  ColorRange* = enum
    ## Named as FFmpeg names it, and numbered as its AVColorRange.
    crSource = "source" ## as the first video has it
    crLimited = "tv"
    crFull = "pc"
  ColorSpace* = enum
    ## The matrix between Y'CbCr and RGB, named as FFmpeg names it. Each but
    ## the first is its AVColorSpace's number.
    csSource = (-1, "source") ## as the first video has it
    csBt709 = (1, "bt709")
    csFcc = (4, "fcc")
    csBt470bg = (5, "bt470bg")
    csSmpte170m = (6, "smpte170m")
    csSmpte240m = (7, "smpte240m")
    csBt2020nc = (9, "bt2020nc")
  Scale* = object
    factor*: float64
    algo*: ScaleAlgo
  VideoSettings* = object
    codec*: string = "auto"
    profile*: string = ""
    preset*: string = ""
    pixFmt*: AVPixelFormat = AV_PIX_FMT_NONE # none is the first video's
    colorRange*: ColorRange
    colorSpace*: ColorSpace = csSource
    scales*: seq[Scale]
    frameRate*: AVRational = AVRational(num: 0, den: 0)
    bitrate*: int64 = -1
    gop*: int = -1
    crf*: int8 = -1
    vfr*: bool = false
  AudioSettings* = object
    codec*: string = "auto"
    layout*: string = ""
    bitrate*: int64 = -1
    normalize*: Norm = Norm(kind: nkNull)

func scaleFactor*(video: VideoSettings): float64 =
  ## What the steps of `scales` come to, 1.0 with none.
  result = 1.0
  for s in video.scales:
    result *= s.factor

type VideoHook* = proc (frame: ptr AVFrame, data: pointer): ptr AVFrame {.nimcall, gcsafe.}

type
  MarkerColor* = enum
    mcBlue = "blue", mcRed = "red", mcOrange = "orange", mcYellow = "yellow",
    mcGreen = "green", mcCyan = "cyan", mcPurple = "purple", mcPink = "pink",
    mcWhite = "white"
  Marker* = object
    ## A named point (dur=0) or span on the timeline.
    start*, dur*: int64
    name*, note*: string
    color*: MarkerColor
  SourceMarker* = object
    ## A marker in the inputs' time, laid end to end, placed on the timeline
    ## through the cuts. `stop` equal to `start` makes it a point.
    start*, stop*: TimeSpec
    name*, note*: string
    color*: MarkerColor

func hex*(c: MarkerColor): string {.raises: [].} =
  ## The color as "#RRGGBB", for the formats that take any color.
  case c
  of mcBlue: "#2D7FF9"
  of mcRed: "#E53935"
  of mcOrange: "#FB8C00"
  of mcYellow: "#FDD835"
  of mcGreen: "#43A047"
  of mcCyan: "#00ACC1"
  of mcPurple: "#8E24AA"
  of mcPink: "#EC407A"
  of mcWhite: "#FFFFFF"

func toMarkerColor*(s: string, color: var MarkerColor): bool {.raises: [].} =
  ## Whether `s` names a marker color, setting `color` to it if so.
  for c in MarkerColor:
    if s == $c:
      color = c
      return true

type
  SetAction* = tuple[actions: Actions, start, stop: TimeSpec, append: bool]
    ## `actions` over a range; with `append`, added to what the range has.

  EditOptions* {.inheritable.} = object
    ## What to edit, and how its cuts are decided.
    inputs*: seq[string]
    margin*: (TimeSpec, TimeSpec) = (millis(200), millis(200))
    introMargin*: Option[TimeSpec]
    outroMargin*: Option[TimeSpec]
    smooth*: (TimeSpec, TimeSpec) = (millis(200), millis(100))
    edit*: EditExpr = edit(audioMethod())
    whenInactive*: Actions = aCut
    whenActive*: Actions = aNil
    labeledEdits*: seq[tuple[label: int, expr: EditExpr]]
    labeledWhens*: seq[tuple[label: int, action: Actions]]
    setAction*: seq[SetAction]
    markers*: seq[SourceMarker] # in the inputs' frames end to end, like setActionConcat
    adds*: seq[AddSpec] # `add:` overlays (see AddSpec)
    layers*: seq[LayerSpec] # library-only overlays
    transition*: TimeSpec = frames(0) # 0 disables; otherwise its duration
    transitionMinCut*: TimeSpec = millis(1000)
    placedTransitions*: seq[PlacedTransition] # library-only: chosen in an editor
    timebase*: AVRational = AVRational(num: 0, den: 0)
    licenseKey*: string # -k/--license-key; gates paid features (see license.nim)

    # Fields narrower than a pointer, together so alignment adds no padding
    resolution*: Option[(int32, int32)] # the timeline's frame size; the first video's with none
    sampleRate*: cint = -1
    background*: Option[RGBColor] = none(RGBColor)
    transitionKind*: TransitionKind
    setActionConcat*: bool # library-only: setAction frames run across the inputs end to end

  Mux* = enum
    ## Where an mp4 or mov keeps its index. Other containers have one way.
    muxFaststart ## at the front, so playback can start before the file is whole
    muxFragmented ## in pieces through the file, which a pipe needs
    muxPlain ## at the end, as it is written

  RenderOptions* = object
    ## How an edit is rendered as media, beside its video and audio settings.
    videoHook*: VideoHook
    videoHookData*: pointer
    mux*: Mux
    removeVideo*, removeAudio*, removeSubtitles*, removeData*: bool
    mixAudioStreams*: bool
    chapters*: bool = true ## named markers as chapters
    seek*: bool = true ## off decodes every source from its start
    partialLossless*: bool = true ## off re-encodes video that could be copied

  mainArgs* = object of EditOptions
    ## The command line's options. A program gives `EditOptions` and
    ## `RenderOptions` themselves.
    videoHook*: VideoHook
    videoHookData*: pointer
    `export`*: ExportSpec
    output*: string

    # URL download Options
    ytDlpLocation*: string = "yt-dlp"
    outputFormat*: string
    ytDlpExtras*: string

    flags: uint32
    progress*: BarType = modern
    urlInput*: bool = false

genFlagInterface(mainArgs)

func renderOptions*(args: mainArgs): RenderOptions =
  ## The render the command line's flags ask for.
  RenderOptions(videoHook: args.videoHook, videoHookData: args.videoHookData,
    mux: (if args.fragmented and not args.noFragmented: muxFragmented
      elif args.noFaststart: muxPlain
      else: muxFaststart),
    removeVideo: args.vn, removeAudio: args.an, removeSubtitles: args.sn,
    removeData: args.dn, mixAudioStreams: args.mixAudioStreams,
    chapters: not args.noChapters, seek: not args.noSeek,
    partialLossless: not args.noPartialLossless)

var isDebug* = false
var quiet* = false
var noCache* = false
let start* = epochTime()
let noColor* = getEnv("NO_COLOR") != "" or getEnv("AV_LOG_FORCE_NOCOLOR") != ""

var logHook* {.threadvar.}: LogHook
  ## When set, warnings and notices on this thread go here instead of stderr.

proc conwrite*(msg: string) {.raises: [].} =
  if not quiet:
    try:
      when defined(emscripten):
        wasmProgressWrite(("  " & msg).cstring)
      else:
        let columns = terminalWidth()
        let buffer: string = " ".repeat(max(0, columns - msg.len - 3))
        stderr.write("  " & msg & buffer & "\r")
      stderr.flushFile()
    except IOError:
      discard

proc debug*(msg: string) {.raises: [].} =
  if isDebug:
    conwrite ""
    try:
      if noColor:
        stderr.writeLine(&"Debug: {msg}")
      else:
        stderr.styledWriteLine(fgGreen, "Debug: ", resetStyle, msg)
    except IOError:
      discard

proc notice*(msg: string) {.raises: [].} =
  ## A plain status line for the user, e.g. the render summary.
  if logHook != nil:
    logHook(msg)
    return
  try:
    stderr.writeLine(msg)
  except IOError:
    discard

proc warning*(msg: string) {.raises: [].} =
  if logHook != nil:
    logHook("Warning! " & msg)
    return
  if not quiet:
    conwrite ""
    try:
      if noColor:
        stderr.write(&"Warning! {msg}\n")
      else:
        stderr.styledWriteLine(fgYellow, "Warning! ", msg, resetStyle)
    except IOError:
      discard

when defined(windows):
  proc cExit(code: cint) {.importc: "_exit", header: "<stdlib.h>", noreturn.}
else:
  proc cExit(code: cint) {.importc: "_exit", header: "<unistd.h>", noreturn.}

proc printError*(msg: string) {.raises: [].} =
  conwrite ""
  try:
    if noColor:
      stderr.writeLine(&"Error! {msg}")
    else:
      stderr.styledWriteLine(fgRed, bgBlack, "Error! ", msg, resetStyle)
  except IOError:
    discard

proc fatal*(msg: string) {.noreturn, raises: [].} =
  ## Print and exit immediately. For the CLI's top level and signal handlers,
  ## where raising isn't possible or wanted.
  printError(msg)
  # _exit, not quit: exit() runs C++ static destructors, and ggml's Metal
  # backend asserts in one when a failed model load left buffers behind —
  # turning a clean error message into a crash dump.
  try:
    stdout.flushFile()
    stderr.flushFile()
  except IOError:
    discard
  cExit(1)

proc error*(msg: sink string) {.noreturn, raises: [AutoEditorError].} =
  raise newException(AutoEditorError, msg)


type StringInterner* = Table[string, ptr string]

proc intern*(interner: var StringInterner, s: string): ptr string {.raises: [].} =
  result = interner.getOrDefault(s)
  if result != nil:
    return result

  result = cast[ptr string](alloc0(sizeof(string)))
  result[] = s
  interner[s] = result

proc cleanup*(interner: var StringInterner) {.raises: [].} =
  for ptrStr in interner.values:
    `=destroy`(ptrStr[])
    dealloc(ptrStr)
  interner.clear()
