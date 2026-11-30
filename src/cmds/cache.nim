import std/[os, strformat, strutils, terminal]
import ../[about, cli, log]
import ../lib/[paths, text]
import ./help

assertArgumentOptions(cacheOptions, {})


proc main*(args: seq[string]) =
  var positionals: seq[string] = @[]
  parseArgs(args, cacheOptions, "[clean | clear]", "-"):
    positionals.add key

  let cacheDir = getTempDir() / &"ae-{version}"

  if positionals.len > 0 and positionals[0] in ["clean", "clear"]:
    try: removeDir cacheDir
    except OSError as e: error &"Could not clear the cache: {e.msg}"
    return

  var totalSize: BiggestInt = 0
  try:
    for (kind, path) in walkDir(cacheDir):
      if kind == pcFile:
        let (_, key, ext) = agSplitFile(path)
        # Only .bin files with the 16-char hash prefix are cache entries.
        if ext == ".bin" and key.len >= 16:
          let size = getFileSize(path)
          totalSize += size
          let (sizeNum, sizeUnit) = formatBytes(size)

          let hashPart = key[0 ..< 16]
          let restPart = key[16 .. ^1]

          stdout.styledWrite(fgYellow, "entry: ")
          stdout.write "\e[90m", hashPart, "\e[0m"
          stdout.styledWriteLine(restPart, "  ", fgYellow, "size: ", fgGreen, sizeNum,
              fgBlue, sizeUnit, resetStyle)
  except OSError, IOError:
    discard

  if totalSize == 0:
    echo "Empty cache"
    return

  let (totalNum, totalUnit) = formatBytes(totalSize)

  stdout.styledWriteLine("\n", fgYellow, "total cache size: ", fgGreen, totalNum,
      fgBlue, totalUnit, resetStyle)
