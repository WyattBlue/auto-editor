import std/[options, os, parseutils, sequtils, strformat, strutils]
import ./[about, action, cli, conductor, edit, ffmpeg, license, log]
import ./cmds/[cache, desc, info, levels, subdump, whisper]
import ./lib/[audioutil, cliputil, escape, numparse, paths, suggest, term, text]
import ./render/burnsubs
import ./util/[color, parse, rational, timecode]
from ./av import codecAlias
when defined(emscripten):
  import ./av
else:
  import std/osproc
  import ./cmds/completion
  import ./media
  when defined(macosx) or defined(windows) or defined(linux):
    import std/tempfiles
    import ./[mic, wavutil]
  when not defined(windows):
    import std/posix_utils

var micCaptureActive = false
var stopMicCapture = false

proc ctrlc() {.noconv.} =
  if micCaptureActive:
    stopMicCapture = true
  else:
    fatal "Keyboard Interrupt"

setControlCHook(ctrlc)

when defined(debug) and not defined(emscripten) and not defined(windows):
  import std/[posix, strutils]
  proc sigsegvHandler(sig: cint) {.noconv.} =
    writeStackTrace()
    exitnow(1)
  discard signal(SIGSEGV, sigsegvHandler)


proc printHelp() {.noreturn.} =
  let termWidth = max(terminalWidth(), 40)
  let optWidth = clamp(termWidth div 3, 15, 32)
  let helpWidth = termWidth - optWidth - 4

  echo "Usage: [file | url ... | :mic] [options]\n"
  echo "Commands:"
  echo "  " & commands.mapIt(it.name).join(" ") & "\n"
  echo "Options:"

  var currentCat: Categories = cEdit
  var first = true

  for opt in mainOptions:
    if not opt.hidden:
      if opt.c != currentCat or first:
        currentCat = opt.c
        if first:
          first = false
        else:
          echo ""
        echo "  " & categoryName(currentCat) & ":"

      var optStr = "    " & opt.names
      if opt.metavar != "":
        optStr &= " " & opt.metavar

      if optStr.len >= optWidth:
        echo optStr
        let wrapped = wrapText(opt.help, helpWidth, 0)
        for line in wrapped.split("\n"):
          echo " ".repeat(optWidth) & line
      else:
        let padding = optWidth - optStr.len
        let wrapped = wrapText(opt.help, helpWidth, optWidth)
        let helpLines = wrapped.split("\n")
        echo optStr & " ".repeat(padding) & helpLines[0]
        for i in 1 ..< helpLines.len:
          echo helpLines[i]

  echo "\n    -h, --help" & " ".repeat(optWidth - 14) &
    wrapText("Show info about this program then exit", helpWidth, optWidth)
  echo ""
  quit(0)

proc parseTwoLengths(val, opt: string): (TimeSpec, TimeSpec) =
  var vals = val.strip().split(",")
  if vals.len == 1:
    vals.add vals[0]
  if vals.len != 2:
    error &"{opt} has too many arguments."
  if "end" in vals:
    error "Invalid number: 'end'"
  if "start" in vals:
    error "Invalid number: 'start'"
  return (parseTime(vals[0]), parseTime(vals[1]))

proc parseLength(val, opt: string): TimeSpec =
  let val = val.strip()
  if val == "end" or val == "start":
    error &"{opt}: Invalid number: '{val}'"
  return parseTime(val)

proc parseTransition(val: string): (TransitionKind, TimeSpec, TimeSpec) =
  result[2] = millis(1000) # default minimum cut
  let parts = val.split(':')
  # `:` separates the parts, so a clock time or timecode can't be one.
  const noClock = "; ':' separates its parts, so write times like 1s, not 0:01"
  if parts.len > 3:
    error "--transition expects KIND:DURATION[:MIN-CUT]" & noClock
  if parts.len < 2:
    error "--transition expects KIND:DURATION[:MIN-CUT]"
  if not parseTransitionKind(parts[0], result[0]):
    var ids = @["constant-gain"]
    for info in transitionInfo: ids.add info.id
    error &"Unknown transition kind: '{parts[0]}'{didYouMean(parts[0], ids)}"
  result[1] = parseTimeSimple(parts[1])
  if result[1].sign <= 0:
    error "--transition duration must be greater than zero" &
      (if parts.len == 3: noClock else: "")
  if parts.len == 3:
    result[2] = parseTimeSimple(parts[2])
    if result[2].sign < 0:
      error "--transition minimum cut duration cannot be negative"

proc parseTimeRange(val, opt: string): (TimeSpec, TimeSpec) =
  let vals = val.strip().split(",")
  if vals.len < 2:
    error &"{opt} has too few arguments"
  if vals.len > 2:
    error &"{opt} has too many arguments"
  return (parseTime(vals[0]), parseTime(vals[1]))

proc parseMarker(val: string): SourceMarker =
  ## TIME[..END][,NAME[,COLOR[,NOTE]]]; the note keeps any further commas.
  let parts = val.split(",", maxsplit = 3)
  let times = parts[0].strip().split("..")
  if times.len > 2 or times[0] == "":
    error &"--marker needs TIME or START..END, got '{parts[0]}'"
  result.start = parseTime(times[0])
  result.stop = (if times.len == 2: parseTime(times[1]) else: result.start)
  if parts.len > 1: result.name = parts[1]
  if parts.len > 2 and parts[2].strip() != "" and
      not toMarkerColor(parts[2].strip().toLowerAscii, result.color):
    error &"--marker color must be one of: " & MarkerColor.toSeq.join(", ") &
      &"; got '{parts[2]}'"
  if parts.len > 3: result.note = parts[3]

proc parseNum(val, opt: string): float64 =
  let (num, unit) = splitNumStr(val)
  if unit == "%":
    result = num / 100.0
  elif unit == "":
    result = num
  else:
    error &"{opt} has unknown unit: {unit}"

proc parseScale(val, opt: string): seq[Scale] =
  ## `FACTOR[:ALGO][,FACTOR[:ALGO]...]`, each step scaling the one before it.
  for step in val.split(","):
    let parts = step.strip().split(":")
    if parts.len > 2:
      error &"'{step}': {opt} takes FACTOR[:ALGO]"
    let factor = parseNum(parts[0].strip(), opt)
    if not (factor > 0):
      error &"{opt} must be greater than 0"
    var algo = saBicubic
    if parts.len == 2:
      let name = parts[1].strip().toLowerAscii()
      var known = false
      for a in ScaleAlgo:
        if $a == name:
          (algo, known) = (a, true)
      if not known:
        let names = mapIt(ScaleAlgo, $it)
        error &"{opt}: unknown scaling algorithm '{parts[1]}'" &
          didYouMean(name, names) & "\nAlgorithms: " & names.join(", ")
    result.add Scale(factor: factor, algo: algo)

proc parseResolution(val, opt: string): (int32, int32) =
  let vals = val.strip().split(",")
  if len(vals) != 2:
    error &"'{val}': {opt} takes two numbers"

  var a, b: int
  let s0 = vals[0].strip()
  let s1 = vals[1].strip()
  if parseSaturatedNatural(s0, a) != s0.len or parseSaturatedNatural(s1, b) != s1.len:
    error &"'{val}': {opt} takes two numbers"
  if a < 2 or b < 2 or ((a or b) and 1) != 0:
    error &"{opt} must be even and >= 2"
  if a > high(int32) or b > high(int32):
    error &"{opt} got an invalid/too high number"
  return (a.int32, b.int32)

proc parseSampleRate(val: string): cint =
  let (num, unit) = splitNumStr(val)
  var hz = num
  if unit == "kHz" or unit == "KHz":
    hz = num * 1000
  elif unit notin ["", "Hz"]:
    error &"Unknown unit: '{unit}'"
  # Checked as a float: converting to cint first would wrap a huge rate.
  if not (hz >= minSampleRate.float64 and hz <= maxSampleRate.float64):
    error &"Samplerate must be in range [{minSampleRate}, {maxSampleRate}]: '{val}'"
  result = cint(hz)

proc frameRateArg(val, flag: string): AVRational =
  result = (try: parseFrameRate(val) except ValueError as e: error e.msg)
  if result == AVRational(num: 2997, den: 100):
    warning &"29.97 is not the NTSC rate; use `{flag} ntsc` for 30000/1001"
  elif result == AVRational(num: 2997, den: 125) or
      result == AVRational(num: 1199, den: 50):
    warning &"{val} is not the NTSC film rate; use `{flag} ntsc_film` for 24000/1001"
  elif result == AVRational(num: 2997, den: 50):
    warning &"59.94 is not the NTSC rate; use `{flag} 60000/1001`"

when not defined(emscripten):
  proc wantStreams(args: mainArgs): (bool, bool) =
    ## Decide whether the video and/or audio streams are worth downloading,
    ## based on what the output format holds and what --edit needs to analyze.
    var (editV, editA) = args.edit.needs
    for le in args.labeledEdits: # union the needs of every --edit:N method
      let (v, a) = le.expr.needs
      editV = editV or v
      editA = editA or a

    var outV = true
    var outA = true
    if args.preview:
      (outV, outA) = (false, false) # --stats/--preview writes no output file.
    elif args.output notin ["", "-"]:
      let fmt = av_guess_format(nil, cstring(args.output), nil)
      if fmt != nil:
        outV = not args.vn and fmt.video_codec notin [ID_NONE, ID_PNG]
        outA = not args.an and fmt.audio_codec != ID_NONE

    result = (outV or editV, outA or editA)
    if result == (false, false):
      result[1] = true # Always fetch something to read media duration from.

  proc downloadVideo(myInput: string, args: mainArgs): string =
    let (wantVideo, wantAudio) = wantStreams(args)
    conwrite(if wantVideo: "Downloading video..." else: "Downloading audio...")

    let maxHeight = args.resolution.get((0'i32, 0'i32))[1]
    var downloadFormat = ""
    let vid = (if maxHeight != 0: &"bestvideo[height<={maxHeight}]" else: "bestvideo")
    if wantVideo and wantAudio:
      downloadFormat = vid & "+bestaudio"
    elif wantVideo:
      downloadFormat = vid
    else:
      downloadFormat = "bestaudio"

    var outputFormat: string
    if args.outputFormat != "":
      outputFormat = args.outputFormat
    else:
      outputFormat = downloadName(myInput) & ".%(ext)s"

    var cmd: seq[string] = @[]
    if downloadFormat != "":
      cmd.add(@["-f", downloadFormat])

    cmd.add(@["-o", outputFormat, myInput])
    if args.ytDlpExtras != "":
      cmd.add(args.ytDlpExtras.split(" "))

    let ytDlpPath = args.ytDlpLocation
    var location: string
    try:
      location = execProcess(ytDlpPath,
        args = @["--get-filename", "--no-warnings"] & cmd,
        options = {poUsePath}).strip()
    except OSError:
      error "Program `yt-dlp` must be installed and on PATH."

    # Only reuse an existing download if it already has the streams we need.
    var reusable = false
    if fileExists(location):
      try:
        let mi = initMediaInfo(location)
        reusable = (not wantAudio or mi.a.len > 0) and
                   (not wantVideo or mi.v.len > 0)
      except IOError:
        discard

    if not reusable:
      # Set aside, not removed: the old download is still the only one if
      # this one fails.
      let old = location & ".old"
      let hadOld = fileExists(location)
      if hadOld:
        try: moveFile(location, old)
        except CatchableError: error &"Couldn't move old download: {location}"

      let p = startProcess(ytDlpPath, args = cmd, options = {poUsePath,
          poParentStreams})
      defer: p.close()
      discard p.waitForExit()

      if hadOld:
        let failed = not fileExists(location)
        try:
          if failed: moveFile(old, location)
          else: removeFile(old)
        except CatchableError: discard
        if failed:
          error &"Download failed; the old one is kept: {location}"

    if not fileExists(location):
      error &"Download file wasn't created: {location}"

    return location

proc listAvailableFilters(): string =
  result = "Filters:"
  var opaque: pointer = nil
  var filter: ptr AVFilter = av_filter_iterate(addr opaque)

  while filter != nil:
    if filter.name != nil:
      result &= &" {filter.name}"
    filter = av_filter_iterate(addr opaque)

proc parseActions(val: string): Actions =
  try:
    return action.parseActions(val)
  except ActionParseError as e:
    error e.msg

proc parseAddBool(val: string): bool =
  case val
  of "true", "#t", "1": true
  of "false", "#f", "0": false
  else: error "add: follow-base expects true or false, got: " & val

proc extractAdds(val: string, selector, setActionRef: int, args: var mainArgs): string =
  ## Pull `add:` tokens out of an action value and record them on `args.adds`;
  ## return the remaining action string (atf-8 effects) for the base layer.
  ## `add` is a virtual action, removed before the rest is parsed. Actions chained
  ## after an `add:` token apply to that overlay layer, not the base; actions
  ## before the first `add:` stay base-layer effects. Each `add:` is one
  ## comma-field (colon-separated). Forms: `add:path` (fit-and-center) or
  ## `add:path:x:y:scale` (placed via a `pos` action). Placement is detected by
  ## the trailing three fields parsing as `x` (int), `y` (int), `scale` (float);
  ## everything before them is the path. This keeps Windows paths working (the
  ## drive-letter colon in `C:\dir\img.png` is part of the path), with or without
  ## placement. A trailing `follow-base=<bool>` option may follow either form.
  var keep: seq[string]
  var curAdd = -1 # index in args.adds that trailing actions attach to; -1 = base
  for field in splitUnescaped(val, ',', textOnly = true):
    let f = field.strip()
    if f.startsWith("add:"):
      let rest = f[4 .. ^1]
      var segs = rest.split(":")
      var spec = AddSpec(selector: selector, setActionRef: setActionRef)
      # Pull trailing `key=value` options (e.g. follow-base=0) off the end before
      # placement detection, leaving the remaining segments as PATH[:x:y:scale].
      while segs.len > 1:
        let last = segs[^1].strip()
        let eq = last.find('=')
        if eq <= 0 or last[0 ..< eq] != "follow-base":
          break
        spec.followBase = parseAddBool(last[eq + 1 .. ^1].strip())
        segs.setLen(segs.len - 1)
      # Need at least one path field plus x:y:scale to be a placement. Each of the
      # three may be a ramp (e.g. 0..600); detected by all parsing as keyframes, so
      # everything before them is the path (a Windows drive-letter colon stays put).
      var hasPlacement = false
      if segs.len >= 4:
        try:
          spec.xKf = parseKeyframes(segs[^3].strip())
          spec.yKf = parseKeyframes(segs[^2].strip())
          spec.scaleKf = parseKeyframes(segs[^1].strip())
          hasPlacement = true
        except ActionParseError:
          hasPlacement = false # trailing fields aren't numeric => part of path
      if hasPlacement:
        spec.hasPos = true
        spec.path = segs[0 ..< segs.len - 3].join(":")
        for s in spec.scaleKf:
          if s <= 0.0'f32:
            error "add: scale must be greater than 0.0"
      else:
        spec.path = segs.join(":")
      # `add:confetti...`/`add:drawbox...` name a generator, not a file: the
      # layer is painted, not decoded.
      if spec.path.split(':')[0] in generatorActions:
        spec.generator = spec.path
        spec.path = ""
      elif spec.path.len == 0:
        error "add: missing path"
      args.adds.add spec
      curAdd = args.adds.len - 1
    elif curAdd == -1:
      keep.add field
    else:
      # Chain onto the overlay layer of the most recent `add:`.
      if args.adds[curAdd].effects.len > 0:
        args.adds[curAdd].effects.add ","
      args.adds[curAdd].effects.add f
  keep.join(",")

proc parseSpeed(val, opt: string): float64 =
  result = parseNum(val, opt)
  if result <= 0.0 or result > 99999.0:
    result = 99999.0
  elif result.float32 < minSpeed:
    error &"{opt}: speed must be 0, to cut, or at least 1/99999"

proc actionFromUserSpeed(val: float64): Actions =
  if val == 1.0: aNil
  elif val <= 0.0 or val >= 99999.0: aCut
  else: newActions([Action(kind: actSpeed, val: val)])

proc parseSpeedRange(val: string): SetAction =
  let vals = val.strip().split(",")
  if vals.len < 3:
    error "--set-speed has too few arguments"
  if vals.len > 3:
    error "--set-speed has too many arguments"

  let speed = parseSpeed(vals[0], "--set-speed")
  let action = actionFromUserSpeed(speed)
  return (action, parseTime(vals[1]), parseTime(vals[2]), false)

proc parseActionAndRange(
    val: string, args: var mainArgs): SetAction =
  let parts = splitUnescaped(val.strip(), ',', textOnly = true)
  if parts.len < 3:
    error "--set-action has too few arguments"
  let actionStr = parts[0 ..< parts.len - 2].join(",")
  let startTime = parseTime(parts[^2])
  let endTime = parseTime(parts[^1])
  # `add` works here too: link it to this set-action's range (its index is the
  # length now, since the caller appends the returned tuple next).
  let rest = extractAdds(actionStr, -1, args.setAction.len, args).strip()
  let acts = (if rest == "": aNil else: parseActions(rest))
  return (acts, startTime, endTime, false)

proc parseLabeledFlag(key: string): tuple[matched: bool, kind: CliOption, label: int] =
  ## Detect the generic `:<n>` label suffix on `--edit`/`-e` and `--when`/`-w`.
  ## Returns kind "edit" (label 1..255) or "when" (label 0..255). The suffix must
  ## be a bare integer in range; `--edit:0` is rejected (label 0 is silent-only).
  let ci = key.find(':')
  if ci == -1:
    return (false, coNone, 0)
  let kind =
    case key[0 ..< ci]
    of "-e", "--edit": coEdit
    of "-w", "--when": coWhen
    else: return (false, coNone, 0)
  let suffix = key[ci + 1 .. ^1]
  var n: int
  if not toInt(suffix, n):
    error &"Invalid label in {key}: expected an integer after ':'"
  if kind == coEdit and n == 0:
    error "--edit:0 is invalid (label 0 is reserved for silent; use --when:0 to act on silent sections)"
  if n < 0 or n > 255:
    error &"Label out of range [0, 255] in {key}"
  return (true, kind, n)

proc setLabeledWhen(args: var mainArgs, label: int, action: Actions) =
  for w in args.labeledWhens.mitems:
    if w.label == label:
      w.action.free()
      w.action = action
      return
  args.labeledWhens.add (label: label, action: action)

proc replaceAction(dest: var Actions, replacement: Actions) =
  dest.free()
  dest = replacement

proc setLabeledEdit(args: var mainArgs, label: int, expr: EditExpr) =
  for e in args.labeledEdits.mitems:
    if e.label == label:
      e.expr = expr
      return
  args.labeledEdits.add (label: label, expr: expr)

const mainArgumentOptions = {
  coEdit, coWhenActive, coWhenInactive, coMargin, coIntroMargin, coOutroMargin,
  coSmooth, coTransition, coOutput, coCutOut, coAddIn, coSetSpeed, coSetAction, coMarker,
  coExport, coTimebase, coFrameRate, coSampleRate, coResolution,
  coBackground,
  coYtDlpLocation, coOutputFormat, coYtDlpExtras, coProgress, coVcodec,
  coVideoBitrate, coCrf, coGop, coVprofile, coPreset, coPixFmt, coColorRange, coColorspace,
  coScale, coFont, coAcodec,
  coLayout, coAudioBitrate, coAudioNormalize, coKey, coWhen,
}

assertArgumentOptions(mainOptions, mainArgumentOptions, {coWhen})

proc main() =
  if paramCount() < 1:
    if stdin.isatty():
      echo """Auto-Editor is an automatic video/audio creator and editor. By default, it
will detect silence and create a new video with those sections cut out. By
changing some of the options, you can export to a traditional editor like
Premiere Pro and adjust the edits there, adjust the pacing of the cuts, and
change the method of editing like using audio loudness and video motion to
judge making cuts.
"""
      quit(0)
  else:
    genCmdCases(paramStr(1))

  var args = mainArgs()
  var video = VideoSettings()
  var audio = AudioSettings()
  var showVersion: bool = false
  var expecting = coNone
  # The option as typed, for messages: `expecting` can't tell -c:v from --vcodec.
  var expectingKey = ""
  # Label for a pending "edit"/"when" value (plain --edit => 1).
  var expectingLabel: int = 1
  var parseOptions = true
  var positionalStart = int.high # index of first input after `--`
  # A range option takes ranges until an argument isn't one, as in
  # `--cut 0,30 -30sec,end video.mp4`.
  var moreRanges = coNone

  proc addRange(args: var mainArgs, opt: CliOption, key, optKey: string) =
    case opt
    of coAddIn:
      let span = parseTimeRange(key, optKey)
      args.setAction.add (aNil, span[0], span[1], false)
    of coCutOut:
      let span = parseTimeRange(key, optKey)
      args.setAction.add (aCut, span[0], span[1], false)
    else:
      args.setAction.add parseSpeedRange(key)

  func isKnownOption(key: string): bool =
    for opt in mainOptions:
      for name in opt.names.split(", "):
        if key == name.strip():
          return true
    false

  let cmdLineParams = commandLineParams()
  for key in cmdLineParams:
    if moreRanges != coNone:
      if parseOptions and expecting == coNone:
        try:
          args.addRange(moreRanges, key, expectingKey)
          continue
        except AutoEditorError as e:
          # A mistyped range would otherwise be taken for an input file.
          if ',' in key and not key.startsWith("--") and not fileExists(key):
            error e.msg
      moreRanges = coNone
    if parseOptions and expecting == coNone and key == "--":
      parseOptions = false
      positionalStart = args.inputs.len
      continue
    if expecting == coNone:
      # Generic `--edit:N` / `-e:N` / `--when:N` / `-w:N`. Plain `--edit` and the
      # named `--when-*` aliases have no `:` suffix, so they fall through to
      # genCliMacro below (which sets the corresponding `expecting` enum).
      if parseOptions:
        let lf = parseLabeledFlag(key)
        if lf.matched:
          expecting = lf.kind
          expectingLabel = lf.label
          expectingKey = key
          continue
        if genCliMacro(key, args, mainOptions):
          expectingKey = key
          continue
        if key in ["-h", "--help"]:
          printHelp()
        if key.startsWith("--"):
          error &"Unknown option: {key}{optionDidYouMean(key, mainOptions)}"
    elif key in ["-h", "--help"]:
      printHelp()
    elif key.startsWith("--") or isKnownOption(key) or
        parseLabeledFlag(key).matched:
      error &"{expectingKey} needs argument, got option: {key}"
    case expecting
    of coNone:
      args.inputs.add key
    of coEdit:
      if expectingLabel == 1:
        args.edit = parseEdit(key)
      else:
        setLabeledEdit(args, expectingLabel, parseEdit(key))
    of coExport:
      args.`export` = parseExportString(key)
    of coOutput:
      args.output = key
    of coWhen:
      # Generic `--when:N` / `-w:N`. Labels 0 and 1 share storage with the named
      let rest = extractAdds(key, expectingLabel, -1, args)
      if rest.strip() != "":
        case expectingLabel
        of 0: replaceAction(args.whenInactive, parseActions(rest))
        of 1: replaceAction(args.whenActive, parseActions(rest))
        else: setLabeledWhen(args, expectingLabel, parseActions(rest))
    of coWhenInactive:
      let rest = extractAdds(key, 0, -1, args)
      if rest.strip() != "":
        replaceAction(args.whenInactive, parseActions(rest))
    of coWhenActive:
      let rest = extractAdds(key, 1, -1, args)
      if rest.strip() != "":
        replaceAction(args.whenActive, parseActions(rest))
    of coAddIn, coCutOut, coSetSpeed:
      args.addRange(expecting, key, expectingKey)
      moreRanges = expecting
    of coSetAction:
      args.setAction.add parseActionAndRange(key, args)
    of coMarker:
      args.markers.add parseMarker(key)
    of coYtDlpLocation:
      args.ytDlpLocation = key
    of coOutputFormat:
      args.outputFormat = key
    of coYtDlpExtras:
      args.ytDlpExtras = key
    of coScale:
      video.scales = parseScale(key, expectingKey)
    of coFont:
      fallbackFont = key
    of coResolution:
      args.resolution = some(parseResolution(key, expectingKey))
    of coBackground:
      try: args.background = some(parseColor(key))
      except ValueError as e: error e.msg
    of coSampleRate:
      args.sampleRate = parseSampleRate(key)
    of coTimebase:
      args.timebase = frameRateArg(key, "-tb")
    of coFrameRate:
      if key == "vfr":
        (video.vfr, video.frameRate) = (true, AVRational(num: 0, den: 0))
      else:
        (video.vfr, video.frameRate) = (false, frameRateArg(key, "-r"))
    of coVcodec:
      video.codec = codecAlias(key)
    of coVideoBitrate:
      video.bitrate = parseBitrate(key)
    of coCrf:
      var val: int
      if key.len == 0 or parseSaturatedNatural(key, val) != key.len:
        error "invalid constant rate factor: " & key
      if val > 63: error "constant rate factor is too high: " & key
      video.crf = val.int8
    of coGop:
      var val: int
      if key.len == 0 or parseSaturatedNatural(key, val) != key.len or val < 1:
        error "invalid gop size: " & key
      video.gop = val
    of coVprofile:
      video.profile = key
    of coPreset:
      video.preset = key
    of coPixFmt:
      video.pixFmt = av_get_pix_fmt(key.cstring)
      if video.pixFmt == AV_PIX_FMT_NONE:
        error &"Unknown pixel format: {key}"
    of coColorRange:
      # FFmpeg's names for the two.
      case key.toLowerAscii
      of "tv", "limited", "mpeg": video.colorRange = crLimited
      of "pc", "full", "jpeg": video.colorRange = crFull
      else: error &"{expectingKey} must be tv or pc, not '{key}'"
    of coColorspace:
      let name = key.toLowerAscii
      var known = false
      # Spelled out: an enum with gaps in its numbers can't be counted through.
      const spaces = [csBt709, csSmpte170m, csBt470bg, csBt2020nc, csSmpte240m, csFcc]
      for space in spaces:
        if $space == name:
          (video.colorSpace, known) = (space, true)
      if not known:
        let names = mapIt(spaces, $it)
        error &"{expectingKey}: unknown color space '{key}'" &
          didYouMean(name, names) & "\nColor spaces: " & names.join(", ")
    of coAcodec:
      audio.codec = codecAlias(key)
    of coLayout:
      audio.layout = key
    of coAudioNormalize:
      audio.normalize = parseNorm(key)
    of coAudioBitrate:
      audio.bitrate = parseBitrate(key)
      if audio.bitrate < 1000 and audio.bitrate != 0:
        error &"{expectingKey} must be at least 1000 bits per second"
    of coProgress:
      try:
        args.progress = parseEnum[BarType](key)
      except ValueError:
        error &"{key} is not a choice for --progress\nchoices are:\n  modern, classic, ascii, machine, none"
    of coMargin:
      args.margin = parseTwoLengths(key, expectingKey)
    of coIntroMargin:
      args.introMargin = some(parseLength(key, expectingKey))
    of coOutroMargin:
      args.outroMargin = some(parseLength(key, expectingKey))
    of coSmooth:
      args.smooth = parseTwoLengths(key, expectingKey)
    of coTransition:
      (args.transitionKind, args.transition, args.transitionMinCut) =
        parseTransition(key)
    of coKey:
      args.licenseKey = key
    else:
      discard
    expecting = coNone
    expectingLabel = 1

  if expecting != coNone:
    error &"{expectingKey} needs argument."

  if showVersion:
    echo version
    quit(0)

  when defined(emscripten):
    useWebCodecs = args.webCodecs

  if args.inputs.len == 0 and isDebug:
    echo "Auto-Editor: ", version
    when defined(windows):
      echo "OS: Windows ", when hostCPU == "amd64": "x86_64" else: hostCPU
    elif defined(emscripten):
      echo (when hostCPU == "wasm32": "OS: wasm32" else: "OS: wasm64")
    else:
      let plat = uname()
      echo "OS: ", plat.sysname, " ", plat.release, " ", plat.machine
    echo listAvailableFilters()
    quit(0)

  # Fail fast on `add` (a CLI-only signal) before any expensive analysis.
  # Multiple inputs are handled later by the multi-source render/export policy
  # in conductor.editMedia, which also covers imported timelines.
  if args.adds.len > 0:
    requireLicense(args.licenseKey, "use the `add` action", "cli-add")

  var micTempPath = ""
  defer:
    if micTempPath != "" and fileExists(micTempPath):
      removeFile(micTempPath)

  for i, myInput in args.inputs:
    if myInput == ":mic":
      when defined(macosx) or defined(windows) or
          (defined(linux) and not defined(emscripten)):
        if args.inputs.len != 1:
          error "Microphone capture (:mic) cannot be combined with other inputs."
        if args.output == "":
          args.output = "mic_ALTERED.wav"
        let outputExt = agSplitFile(args.output).ext.toLowerAscii
        let keepRecording = args.`export`.kind notin
          {exAuto, exDefault, exClipSequence} or
          outputExt in [".xml", ".fcpxml", ".mlt", ".kdenlive", ".otio", ".edl",
                        ".json", ".v1", ".v2", ".v3"]
        var capturePath: string
        if keepRecording:
          if args.output == "-" or isDevicePath(args.output):
            capturePath = "mic_RECORDING.mka"
          else:
            let (outDir, outName, _) = agSplitFile(args.output)
            capturePath = (outDir / outName) & "_RECORDING.mka"
        else:
          let (tempFile, tempPath) = createTempFile("auto-editor-mic-", ".mka")
          tempFile.close()
          micTempPath = tempPath
          capturePath = tempPath
        let recordingCodec = resolveRecordingCodec(keepRecording,
          audio.codec)
        if recordingCodec != "auto":
          validateAudioCodec(recordingCodec, capturePath)
        stopMicCapture = false
        micCaptureActive = true
        if args.sampleRate > 0 or recordingCodec != "auto":
          block:
            let (rawFile, rawPath) = createTempFile("auto-editor-mic-raw-", ".mka")
            rawFile.close()
            # What was said can't be said again: once the file holds
            # anything, a failure leaves it where it is.
            var kept = false
            defer:
              if not kept and fileExists(rawPath):
                removeFile(rawPath)
            try:
              recordMic(rawPath, addr stopMicCapture)
              micCaptureActive = false
              transcodeAudio(rawPath, capturePath, 0, args.sampleRate,
                recordingCodec)
            except AutoEditorError as e:
              kept = (try: getFileSize(rawPath) > 0 except OSError: false)
              if kept:
                error e.msg & "\nThe recording is kept at: " & rawPath
              raise
        else:
          recordMic(capturePath, addr stopMicCapture)
          micCaptureActive = false
        args.inputs[i] = capturePath
      else:
        error "Microphone capture (:mic) is not supported on this platform."
    elif myInput.startsWith("http://") or myInput.startsWith("https://"):
      when defined(emscripten):
        error "URL inputs are not supported in the wasm build."
      else:
        args.inputs[i] = downloadVideo(myInput, args)
        args.urlInput = true
    elif agSplitFile(myInput).ext == "":
      if dirExists(myInput):
        error "Input must be a file or a URL, not a directory."
      if myInput.startsWith("-"):
        if i >= positionalStart:
          error &"Input file doesn't exist: {myInput}"
        error &"Option/Input file doesn't exist: {myInput}"
      error &"Input file must have an extension: {myInput}"

  editMedia(args, video, audio)

when isMainModule:
  try:
    main()
  except AutoEditorError as e:
    fatal e.msg
