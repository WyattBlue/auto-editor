## Decodes H.264 and HEVC with VideoToolbox, many frames at a time. FFmpeg's
## own VideoToolbox decoder waits for each frame before sending the next, which
## is several times slower than decoding on every core. A caller sends packets
## and receives frames in presentation order, each to be released once read.

import std/locks

const
  cfHeader = "<CoreFoundation/CoreFoundation.h>"
  vtHeader = "<VideoToolbox/VideoToolbox.h>"
  # Enough in flight to keep the decoder busy, and few enough to bound memory.
  maxFlight = 24
  noPts = low(int64)
  readOnly = 1'u64 # kCVPixelBufferLock_ReadOnly

type
  KeyCallbacks {.importc: "CFDictionaryKeyCallBacks", header: cfHeader.} = object
  ValueCallbacks {.importc: "CFDictionaryValueCallBacks", header: cfHeader.} = object
  CMTime {.importc, header: vtHeader, bycopy.} = object

  CallbackRecord {.bycopy.} = object
    callback: proc (ctx, source: pointer, status: int32, flags: uint32,
      image: pointer, pts, duration: CMTime) {.cdecl.}
    ctx: pointer

  VtFrame* = object
    buffer*: pointer ## what `vtRelease` takes
    data*: array[2, ptr uint8] ## luma, then interleaved chroma
    stride*: array[2, cint]
    width*, height*: cint
    skip*: bool
    pts*: int64

  Held = object
    buffer: pointer
    pts: int64
    skip: bool

  Tag = object
    vt: VtDecoder
    pts: int64
    skip: bool
    slot: int

  VtObj = object
    session, desc: pointer
    lock: Lock
    landed: Cond
    # Decoded frames waiting for their turn. VideoToolbox's threads add to it,
    # so it is C's memory: they have no Nim heap.
    held: ptr UncheckedArray[Held]
    heldLen, heldCap: int
    flight: array[maxFlight, Tag]
    flying: array[maxFlight, bool]
    inFlight: int
    lastDts: int64
    noDts, flushed: bool
    errors: int

  VtDecoder* = ptr VtObj

var
  keyCallbacks {.importc: "kCFTypeDictionaryKeyCallBacks", header: cfHeader.}: KeyCallbacks
  valueCallbacks {.importc: "kCFTypeDictionaryValueCallBacks", header: cfHeader.}: ValueCallbacks

proc c_calloc(n, size: csize_t): pointer {.importc: "calloc", header: "<stdlib.h>".}
proc c_realloc(p: pointer, size: csize_t): pointer {.importc: "realloc", header: "<stdlib.h>".}
proc c_free(p: pointer) {.importc: "free", header: "<stdlib.h>".}

proc CFRelease(cf: pointer) {.importc, header: cfHeader.}
proc CFRetain(cf: pointer): pointer {.importc, header: cfHeader.}
proc CFStringCreateWithCString(alloc: pointer, s: cstring, encoding: uint32): pointer
  {.importc, header: cfHeader.}
proc CFDataCreate(alloc: pointer, bytes: ptr uint8, len: int): pointer {.importc, header: cfHeader.}
proc CFNumberCreate(alloc: pointer, kind: int, value: pointer): pointer {.importc, header: cfHeader.}
proc CFDictionaryCreate(alloc: pointer, keys, values: ptr pointer, n: int,
  keyCalls: ptr KeyCallbacks, valueCalls: ptr ValueCallbacks): pointer {.importc, header: cfHeader.}

proc CMVideoFormatDescriptionCreate(alloc: pointer, codec: uint32, width,
  height: int32, extensions: pointer, desc: ptr pointer): int32 {.importc, header: vtHeader.}
proc CMBlockBufferCreateWithMemoryBlock(alloc, memory: pointer, length: csize_t,
  blockAlloc, source: pointer, offset, dataLength: csize_t, flags: uint32,
  blockOut: ptr pointer): int32 {.importc, header: vtHeader.}
proc CMBlockBufferReplaceDataBytes(source, dest: pointer, offset,
  length: csize_t): int32 {.importc, header: vtHeader.}
proc CMSampleBufferCreateReady(alloc, data, desc: pointer, samples,
  timings: int, timing: pointer, sizes: int, size: ptr csize_t,
  sample: ptr pointer): int32 {.importc, header: vtHeader.}

proc VTDecompressionSessionCreate(alloc, desc, spec, wanted: pointer,
  callback: ptr CallbackRecord, session: ptr pointer): int32 {.importc, header: vtHeader.}
proc VTDecompressionSessionDecodeFrame(session, sample: pointer, flags: uint32,
  source: pointer, info: ptr uint32): int32 {.importc, header: vtHeader.}
proc VTDecompressionSessionWaitForAsynchronousFrames(session: pointer): int32
  {.importc, header: vtHeader.}
proc VTDecompressionSessionInvalidate(session: pointer) {.importc, header: vtHeader.}

proc CVPixelBufferLockBaseAddress(buffer: pointer, flags: uint64): int32
  {.importc, header: vtHeader.}
proc CVPixelBufferUnlockBaseAddress(buffer: pointer, flags: uint64): int32
  {.importc, header: vtHeader.}
proc CVPixelBufferGetBaseAddressOfPlane(buffer: pointer, plane: csize_t): pointer
  {.importc, header: vtHeader.}
proc CVPixelBufferGetBytesPerRowOfPlane(buffer: pointer, plane: csize_t): csize_t
  {.importc, header: vtHeader.}
proc CVPixelBufferGetWidth(buffer: pointer): csize_t {.importc, header: vtHeader.}
proc CVPixelBufferGetHeight(buffer: pointer): csize_t {.importc, header: vtHeader.}

func fourcc(s: string): uint32 =
  for c in s: result = (result shl 8) or uint32(c)

proc cfString(s: string): pointer =
  CFStringCreateWithCString(nil, s.cstring, 0x08000100'u32) # UTF-8

proc dictionary(key, value: pointer): pointer =
  CFDictionaryCreate(nil, addr key, addr value, 1, addr keyCallbacks, addr valueCallbacks)

proc onFrame(ctx, source: pointer, status: int32, flags: uint32, image: pointer,
    pts, duration: CMTime) {.cdecl.} =
  let vt = cast[VtDecoder](ctx)
  let tag = cast[ptr Tag](source)
  acquire vt.lock
  if status == 0 and image != nil:
    if vt.heldLen == vt.heldCap:
      vt.heldCap = if vt.heldCap == 0: 64 else: vt.heldCap * 2
      vt.held = cast[typeof(vt.held)](c_realloc(vt.held, csize_t(sizeof(Held) * vt.heldCap)))
    vt.held[vt.heldLen] = Held(buffer: CFRetain(image), pts: tag.pts, skip: tag.skip)
    inc vt.heldLen
  else:
    inc vt.errors
  vt.flying[tag.slot] = false
  dec vt.inFlight
  broadcast vt.landed
  release vt.lock

proc openVtDecoder*(hevc: bool, extradata: ptr uint8, extradataSize, width,
    height: cint, bits: int, fullRange: bool): VtDecoder =
  ## A decoder for a stream whose `extradata` is an avcC or hvcC box, as MP4
  ## and Matroska have it. Nil if VideoToolbox won't take it.
  if extradata == nil or extradataSize < 8 or extradata[] != 1:
    return nil
  let extra = CFDataCreate(nil, extradata, extradataSize)
  let atom = cfString(if hevc: "hvcC" else: "avcC")
  let atoms = dictionary(atom, extra)
  let atomsKey = cfString("SampleDescriptionExtensionAtoms")
  let extensions = dictionary(atomsKey, atoms)
  var desc: pointer
  let made = CMVideoFormatDescriptionCreate(nil,
    fourcc(if hevc: "hvc1" else: "avc1"), width, height, extensions, addr desc)
  for used in [extensions, atomsKey, atoms, atom, extra]: CFRelease(used)
  if made != 0:
    return nil

  # The decoder's own format: it converts to any other far slower than it decodes.
  var format = int32 fourcc(
    if bits == 10: (if fullRange: "xf20" else: "x420")
    else: (if fullRange: "420f" else: "420v"))
  let formatNumber = CFNumberCreate(nil, 3, addr format) # kCFNumberSInt32Type
  let formatKey = cfString("PixelFormatType")
  let wanted = dictionary(formatKey, formatNumber)
  CFRelease(formatKey)
  CFRelease(formatNumber)

  result = cast[VtDecoder](c_calloc(1, csize_t sizeof(VtObj)))
  initLock result.lock
  initCond result.landed
  result.desc = desc
  result.lastDts = noPts
  var record = CallbackRecord(callback: onFrame, ctx: result)
  let created = VTDecompressionSessionCreate(nil, desc, nil, wanted, addr record,
    addr result.session)
  CFRelease(wanted)
  if created != 0:
    CFRelease(desc)
    deinitLock result.lock
    deinitCond result.landed
    c_free(result)
    return nil

proc fail(vt: VtDecoder) =
  withLock vt.lock: inc vt.errors

proc send*(vt: VtDecoder, data: ptr uint8, size: cint, pts, dts: int64, skip: bool) =
  ## Sends one packet, waiting while as many as may be are being decoded.
  let size = csize_t(size)
  var sampleSize = size
  var blk, sample: pointer
  if CMBlockBufferCreateWithMemoryBlock(nil, nil, size, nil, nil, 0, size, 1,
      addr blk) != 0: # kCMBlockBufferAssureMemoryNowFlag
    vt.fail()
    return
  let filled = CMBlockBufferReplaceDataBytes(data, blk, 0, size) == 0 and
    CMSampleBufferCreateReady(nil, blk, vt.desc, 1, 0, nil, 1, addr sampleSize,
      addr sample) == 0
  CFRelease(blk)
  if not filled:
    vt.fail()
    return

  var slot = 0
  withLock vt.lock:
    while vt.inFlight >= maxFlight: wait(vt.landed, vt.lock)
    while vt.flying[slot]: inc slot
    vt.flying[slot] = true
    vt.flight[slot] = Tag(vt: vt, pts: pts, skip: skip, slot: slot)
    inc vt.inFlight
    if dts == noPts: vt.noDts = true
    else: vt.lastDts = dts

  # kVTDecodeFrame_EnableAsynchronousDecompression
  let status = VTDecompressionSessionDecodeFrame(vt.session, sample, 1,
    addr vt.flight[slot], nil)
  CFRelease(sample)
  if status != 0:
    # The callback isn't always called for a frame refused here.
    withLock vt.lock:
      if vt.flying[slot]:
        vt.flying[slot] = false
        dec vt.inFlight
        inc vt.errors

proc flush*(vt: VtDecoder) =
  ## No more packets: waits for every frame still being decoded.
  discard VTDecompressionSessionWaitForAsynchronousFrames(vt.session)
  withLock vt.lock: vt.flushed = true

proc receive*(vt: VtDecoder, frame: var VtFrame): bool =
  ## The next frame in presentation order, if it is sure to be the next. A
  ## frame is sure once nothing still being decoded comes before it, nor can
  ## any packet yet to be sent, whose time is no earlier than the last one's
  ## decode time.
  var held: Held
  withLock vt.lock:
    var best = -1
    for i in 0 ..< vt.heldLen:
      if best < 0 or vt.held[i].pts < vt.held[best].pts: best = i
    result = best >= 0
    if result and not vt.flushed:
      let pts = vt.held[best].pts
      # Without decode times, as many frames as a stream may hold back stand in.
      if (if vt.noDts: vt.heldLen <= 32 else: pts > vt.lastDts):
        result = false
      for s in 0 ..< maxFlight:
        if vt.flying[s] and vt.flight[s].pts <= pts: result = false
    if result:
      held = vt.held[best]
      dec vt.heldLen
      vt.held[best] = vt.held[vt.heldLen]
  if not result:
    return

  discard CVPixelBufferLockBaseAddress(held.buffer, readOnly)
  frame.buffer = held.buffer
  for p in 0 .. 1:
    frame.data[p] = cast[ptr uint8](CVPixelBufferGetBaseAddressOfPlane(held.buffer, csize_t p))
    frame.stride[p] = cint CVPixelBufferGetBytesPerRowOfPlane(held.buffer, csize_t p)
  frame.width = cint CVPixelBufferGetWidth(held.buffer)
  frame.height = cint CVPixelBufferGetHeight(held.buffer)
  frame.pts = held.pts
  frame.skip = held.skip

proc vtRelease*(buffer: pointer) =
  discard CVPixelBufferUnlockBaseAddress(buffer, readOnly)
  CFRelease(buffer)

proc errors*(vt: VtDecoder): int =
  ## Frames it has failed to decode.
  withLock vt.lock: result = vt.errors

proc close*(vt: VtDecoder) =
  if vt == nil: return
  discard VTDecompressionSessionWaitForAsynchronousFrames(vt.session)
  VTDecompressionSessionInvalidate(vt.session)
  CFRelease(vt.session)
  CFRelease(vt.desc)
  for i in 0 ..< vt.heldLen: CFRelease(vt.held[i].buffer)
  c_free(vt.held)
  deinitLock vt.lock
  deinitCond vt.landed
  c_free(vt)
