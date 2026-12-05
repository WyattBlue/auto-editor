import std/[base64, envvars, json, strformat, strutils]
from std/os import expandTilde
import ./log
import ./lib/[base64url, mldsa]
import ./vendor/libp2p/ed25519

const PUBLIC_KEY_HEX = "aa8512235f1e329522c00b23e473a810a31ec8ee9c727cda91c779c9db6aae0f"

# v2 keys are signed with ML-DSA-65 so a quantum computer can't forge them, as
# it could a v1 (Ed25519) key. They're about 4,600 characters, so they're
# handed out as license files as well as text.
const
  V2_PREFIX = "ae2."
  V2_CONTEXT = "auto-editor license v2" # Never the updater's: neither can pass as the other.
  LICENSE_MLDSA_PK_B64 =
    "saSWj1oByt3foLrCFGUrqjkm7Apun63eAuh7T2MpOjhXt6fCy+XdCt4v8hKuiX2izE9BWQ94cJgJ" &
    "lShxj38lGinpK7JurPwp36oEPJ5AlH06RC/fsBjaZ44/wjYHt70N+Z1PkpzQ3x0y2KPyZaDf0i8T" &
    "4Q9gBAr6jvSTda91LEUSuTYjFYgX4nrpGpQZQZ4lZ3zWXL6Nl/e3qZDk/vJWmbicqew+FWSo9O7Y" &
    "sbqcMZGyciNSaKTzn7x8h96JJnRBEEae5IfssJc+xFWzoVBR8YFGEWGxlOEqFxTjBm/bMc2VMxr3" &
    "th41FDE114pSmC1MmYB+ZpIOd5Dfq84bifNNP0oari+iGch0j5mg+cP4vO8ZeFNYWYFDLY6CvxJj" &
    "uJlA+Prkjosy9Ac4/Lo819qKnazg44eq1wZE55uyevQ1tdjK1nw7f6jDsoMDHd+rwpVxrpjVZjXu" &
    "axdWHqyqMHNewzgEf4djFgfFaj1H3A6176nORHG2hHyxccWVaPeBLn0Z9iQNaSMBN0I58F3uZ7pp" &
    "9aA31v0Dj1h88jNyxm4E6xFB/xpdWosk2SuVSZJihJKgBYJfm3sQ2tjbW+ydmx71Fk7z2e/+4RT2" &
    "dS2wVFba8mznyXfUr+iw+E6t0vEzj3nePn2bUsfU1mNTU+gyqZzneCJHGQudPJUuu1iG0JcH4yO3" &
    "a/3Tti/dYPhm8DL4tX0R5pgPcbI0sU1pRf0Wbx8lw9JrAGbF9o3rjy9KmaQEmbTNM58jIGM6rbtG" &
    "wRKhxy3DqMhUfcTkUbm7Auz9bmvHw2LpUu5rNX8MTtRkhH4B7HTFOwhoES57VnpEfUDhRtXqW/Po" &
    "9OzEzbcM0VQ+WpO5uIuUuv3Ag04kho2JZ9g/MLBErSWPITsff2bbq4uj2eEgJvaedxLskQYlxY36" &
    "w+rP3Qh2U4nhmz0lZoFBhxVmsd3/BkrG/DG1hPuhN0kZ3k2dnLRMpTvp8W09AKyC6fAnscnGeVtu" &
    "16ma7Ks71m9FsZUKq5YPt7tff++ouQLO0q919qcLFPVvl6F5U5Ov9RZ6/pFe532CS07ZRyrNuxxi" &
    "nQdyJLvaFrgaAYxT0aOCbPUpblWPsbxstMhyqzkqYyCZlqh+29ZcE1UXsypwxFS4xQSlVkKKaM2Y" &
    "z3uAwnCXkRNguJT24BZtSPHcdqPTj644G5KhubDJv1VXMaAZaL8Quh7G6BhgZzFsRIsuBkd2orPe" &
    "PUyIW0H7UIni5zwufS5dCIYXuNWc9JpQ1aks18obzof61CteSd4p05C6HEIA85roc8+RSucyEctx" &
    "c2dk2FKqctMdb/PDM0M/ewJ94QX3FH1E4+6SYG0yyDIu2jQxtRLbmS4V6hm7cQEAPXfIJstIszEB" &
    "wylov9e89RGcIDFdN8KMMwDvfSybmgyNeI51SEM0tDgmx551A3tDmTxmupkPbpwQdMCWZ5SGmNyg" &
    "33rkDIQjb3CJhBm3UjDGHGAE1rLuQcLgUJTvkoyDq0qYSnXUxT84uQQDZwFCwuuwHYtvW6LwRtv4" &
    "38CfJnH58w8hJGFWmOLI/SEaon9R523kDM+u6YDNJOr+FHwUrTC/cby11RrHZW3LH7KEKmFj+0uL" &
    "Wzk46E8vgUgKZ0rVaGuzkcYq/5ElPDtg6QPMVooBMe7vxOlnEo4/1l6514nFuu8zIVayj3YXdWjv" &
    "aHpWAPK+J6MHsf/K/Vze/9EZPzMrtQ6bwfHc2YXf0OqZjBJefbfpg55wyoD9fRr8te/C6JWlXpp+" &
    "pNLjhzdy2nZy5sXdtZbZJa7XegbdDKGC0DTZr9KLKqwDsN/bG+B74RJb5aTIPLI/6uyLsuS5RIub" &
    "6Whv9s9JcXvT+NSuly+ZeQTU/kK+Nl4es9/eGpF09+bablU0RLC9Cgafx3Ee9RknNp4fKbXSAjYz" &
    "GW2yDytcH8voztDunoSqVw0IgCWqPQ6SBCeKMiyNlnbrwZ5eQdWhdUdjSrx2yOt45NOzGgFAibN3" &
    "WIWwwWBy+0sQzxCac/IJuxWgh25BDMaMU0UBTi+tkhYhTRtnXEgNFCm4hq1IH/MUZ+1mDQpXgpCZ" &
    "ze5rVFRsYmaLdinmLFWEa/ijD8UlLUFOlndPZyVEuQr4UYxCDqLFYEWGHZayOH7mKbNR9E7qIfC8" &
    "BCYUgiBY3qr5cFHHO9AGhD1QqUQ8b2O8wmetncCLMu6i7GJxjXcA2rmpMmeNrmmpsXFCDepW9ICo" &
    "FP4401+oeMHt3dfFYFuuINOw/ekbTMnhi50U05bWytxGqMhC5Ti5nTLVfYPKhui0GAkMb0jtatu3" &
    "GhT1A1Et7GVeR/ZKVs/RXJaNd0NTKuCZiiWXAaKKzlOr6DILVo4FhQZ59POYgaU3SlZ88WVqleyz" &
    "1HGPYjY7HRJdDa4NqboShjC4aLNqFSzA32RS9ETVlULS7axzoB0pwdREb5JFHfVsYls7b2Wl9H8a" &
    "Af93FvyExC/W7iEEg3PVKyJwPsTlYRypHkZfH1yOfwrk8KDYAhHLnu5fxz8KsLpVdM6JBbGcPaqx" &
    "HeHE86goPrNoflzFldSWeF9+pZILf6oq9XlE4K5MCqdJ/xjY8b+g8NqJkFkjBBiZNAyKJlr8R6i6" &
    "20Yie0MzsclYzLGsfKY="
  licenseMldsaPk = base64.decode(LICENSE_MLDSA_PK_B64)

static: doAssert licenseMldsaPk.len == Mldsa65PublicKeySize
const LICENSE_PERIOD_YEARS = 3
const LICENSE_EXPIRY_YEARS = 4
const buildDate = CompileDate  # in "yyyy-MM-dd" text so `<` is chronological.
const
  FREE_RENDER_LONG_SIDE* = 3200'i32
  FREE_RENDER_SHORT_SIDE* = 1800'i32
  FREE_MULTI_SOURCE_LONG_SIDE* = 720'i32
  FREE_MULTI_SOURCE_SHORT_SIDE* = 576'i32

type SizeLimit* = tuple[long, short: int32]

const
  FREE_RENDER*: SizeLimit = (FREE_RENDER_LONG_SIDE, FREE_RENDER_SHORT_SIDE)
  FREE_MULTI_SOURCE*: SizeLimit = (FREE_MULTI_SOURCE_LONG_SIDE,
    FREE_MULTI_SOURCE_SHORT_SIDE)

func `$`*(limit: SizeLimit): string {.raises: [].} =
  $limit.long & "x" & $limit.short

func fits*(width, height: int32, limit: SizeLimit): bool {.raises: [].} =
  ## Long and short sides are compared so portrait gets the rotated limit.
  max(width, height) <= limit.long and min(width, height) <= limit.short

func fitsFreeRenderResolution*(width, height: int32): bool {.raises: [].} =
  fits(width, height, FREE_RENDER)

func fitScale*(width, height: int32, limit: SizeLimit): float64 {.raises: [].} =
  ## The largest scale of `width`x`height` that fits inside `limit`.
  if width <= 0 or height <= 0:
    return 1.0
  min(limit.long.float64 / max(width, height).float64,
    limit.short.float64 / min(width, height).float64)

func normalizeKey*(text: string): string {.raises: [].} =
  ## The key in a license file's text or a pasted key: from `#` to the end of a
  ## line are notes for people (a key has no '#'), and whitespace is how files
  ## and emails wrap it.
  var text = text
  # Notepad and PowerShell save with a BOM, PowerShell's `>` as UTF-16. A key
  # is ASCII, so UTF-16's NULs can just go.
  if text.startsWith("\xFF\xFE") or text.startsWith("\xFE\xFF"):
    text = text[2 .. ^1].replace("\0", "")
  if text.startsWith("\xEF\xBB\xBF"):
    text = text[3 .. ^1]

  for line in text.splitLines:
    for c in line:
      if c == '#': break
      if c notin Whitespace:
        result.add c
  if result != "":
    return

  # A file pasted where newlines don't survive (a one-line field, a CI secret)
  # is all notes now. The key is the run from an "ae2." to the next '#' that
  # has a key's shape; a note could mention "ae2." too, even before an email.
  const keyChars = {'A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.'}
  for segment in text.split('#'):
    var start = segment.find(V2_PREFIX)
    while start >= 0:
      var key = ""
      for c in segment[start .. ^1]:
        if c notin Whitespace:
          key.add c
      if key.count('.') == 2 and key.allCharsInSet(keyChars):
        return key
      start = segment.find(V2_PREFIX, start + 1)

proc validateV2(val, mldsaPk: string): (bool, string) {.raises: [].} =
  let parts = val.split('.')
  if parts.len != 2:
    return (false, "bfmt")

  let (payloadBytes, sigBytes) = (
    try: (b64urlDecode(parts[0]), b64urlDecode(parts[1]))
    except ValueError: return (false, "bfmt")
  )
  if sigBytes.len != Mldsa65SignatureSize:
    return (false, "Bad signature length")
  if not mldsa65Verify(mldsaPk.toOpenArrayByte(0, mldsaPk.high), payloadBytes,
      sigBytes, V2_CONTEXT):
    return (false, "Incorrect key")

  # The version is signed too, so a v2 signature can't vouch for another format.
  let payload = cast[string](payloadBytes)
  let v = try: parseJson(payload){"v"}.getInt except CatchableError: 0
  if v != 2:
    return (false, "Incorrect key")
  (true, payload)

proc validateKeyWith*(val, mldsaPk: string): (bool, string) {.raises: [].} =
  ## `validateKey` checking v2 keys against `mldsaPk`, for tests.
  let val = normalizeKey(val)
  if val == "":
    return (false, "")
  if val.startsWith(V2_PREFIX):
    return validateV2(val[V2_PREFIX.len .. ^1], mldsaPk)

  let parts = val.split('.')
  if parts.len != 2:
    return (false, "bfmt")

  let (payloadBytes, sigBytes) = (
    try: (b64urlDecode(parts[0]), b64urlDecode(parts[1]))
    except ValueError: return (false, "bfmt")
  )

  if sigBytes.len != EdSignatureSize:
    return (false, "Bad signature length")

  var pubKey: EdPublicKey
  if not init(pubKey, PUBLIC_KEY_HEX):
    return (false, "Failed to load public key")

  var sig: EdSignature
  if not init(sig, sigBytes):
    return (false, "Bad signature length")

  if verify(sig, payloadBytes, pubKey):
    return (true, cast[string](payloadBytes))
  return (false, "Incorrect key")

proc validateKey*(val: string): (bool, string) {.raises: [].} =
  ## `val` is a key or a license file's text. On success, the signed JSON payload;
  ## else the reason, which is "" for no key and "bfmt" for a malformed one.
  # Not a default parameter: that would put a copy of the key in every caller's module.
  validateKeyWith(val, licenseMldsaPk)

func addYears*(issued: string, years: int): string =
  ## `issued` must be a valid "yyyy-MM-dd". Feb 29 lands on Feb 28 in non-leap years.
  let year = parseInt(issued[0 ..< 4]) + years
  let isLeap = year mod 4 == 0 and (year mod 100 != 0 or year mod 400 == 0)
  let monthDay = if issued[4 .. ^1] == "-02-29" and not isLeap: "-02-28"
                 else: issued[4 .. ^1]
  &"{year:04}{monthDay}"

func isDate*(s: string): bool =
  if s.len != 10 or s[4] != '-' or s[7] != '-':
    return false
  for i in [0, 1, 2, 3, 5, 6, 8, 9]:
    if s[i] notin '0' .. '9':
      return false
  true

proc warnIfOutOfPeriod(payload: JsonNode) =
  let issued = payload{"issued"}.getStr
  if not issued.isDate:
    return

  let expires = issued.addYears(LICENSE_PERIOD_YEARS)
  let hardExpires = issued.addYears(LICENSE_EXPIRY_YEARS)
  if buildDate >= hardExpires:
    stderr.writeLine(
      "This license is expired, you must buy or renew your license. " &
        "https://app.auto-editor.com/upgrade?from=cli-renew\n\n" &
        "Alternatively, you may use this program without a license key.\n"
    )
    error "License is expired."
  if buildDate >= expires:
    warning &"License update period ended on {expires}. " &
      "Newer auto-editor releases may require a renewal."

proc requireLicense*(args: mainArgs, feature, source: string) =
  ## Gate a paid feature behind a valid license key. The key comes from
  ## `-k`/`--license-key` (stored on `args`) or the `AE_PRIVATE_LK` env var;
  ## either may be `@path` to read a license file instead.
  ## Errors (and exits) with a feature-specific message when no valid key is set.
  var key = args.licenseKey
  if key == "":
    key = getEnv("AE_PRIVATE_LK", "")
  if key.startsWith('@'):
    let path = expandTilde(key[1 .. ^1])
    # A license file is a few KB; this keeps `@/dev/zero` from eating memory.
    const maxSize = 1 shl 20
    key = try:
      var f = open(path)
      defer: f.close()
      var text = newString(maxSize + 1)
      text.setLen(f.readBuffer(addr text[0], text.len))
      if text.len > maxSize:
        error &"That isn't a license file, it's too big: {path}"
      text
    except IOError, OSError:
      error &"Could not read the license file: {path}"
    if normalizeKey(key) == "":
      error &"There's no license key in the license file: {path}"

  let (isValid, reason) = validateKey(key)
  if isValid:
    let payload = parseJson(reason)
    # Subscription tiers must be server validated.
    if payload{"tier"}.getStr == "sub":
      # Just print an error for now
      error "Update auto-editor to a newer version"
    warnIfOutOfPeriod(payload)
    return

  if reason == "":
    error &"You must provide a license key to {feature}.\n" &
      "Set one with -k/--license-key. You can get a key at " &
      "https://app.auto-editor.com/buy?from=" & source
  elif reason == "bfmt":
    error "License key is in a bad format.\nYou can get a key at " &
      "https://app.auto-editor.com/buy?from=cli-bad-key"
  else:
    error reason

proc licenseKeyProvided*(args: mainArgs): bool {.raises: [].} =
  args.licenseKey != "" or getEnv("AE_PRIVATE_LK", "") != ""
