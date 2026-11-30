import std/[strformat, strutils]

func formatBytes*(intSize: BiggestInt): (string, string) =
  if intSize < 1024:
    return ($intSize, "B")
  var size = intSize.float / 1024.0
  for unit in ["KiB", "MiB", "GiB", "TiB"]:
    if size < 1024.0:
      return (&"{size:.2f}", unit)
    size = size / 1024.0
  return (&"{size:.2f}", "PiB")

func visibleLen(s: string): int =
  # Count only visible characters, skipping OSC escape sequences (\e]...\e\)
  var i = 0
  while i < s.len:
    if s[i] == '\e' and i + 1 < s.len and s[i + 1] == ']':
      i += 2
      while i < s.len:
        if s[i] == '\e' and i + 1 < s.len and s[i + 1] == '\\':
          i += 2
          break
        i += 1
    else:
      result += 1
      i += 1

func wrapText*(text: string, width, indent: int): string =
  let text = text.strip(leading = true, trailing = true, chars = {'\n'})
  if text.len == 0:
    return ""
  let indentStr = " ".repeat(indent)
  var outLines: seq[string] = @[]
  var isFirst = true

  for line in text.split("\n"):
    if line.len == 0:
      outLines.add("")
    else:
      # Detect leading whitespace
      var leadingSpaces = 0
      for c in line:
        if c == ' ':
          leadingSpaces += 1
        else:
          break
      let lineIndent = " ".repeat(leadingSpaces)
      let content = line[leadingSpaces .. ^1]

      var currentLine = ""
      for word in content.splitWhitespace():
        if currentLine.len == 0:
          currentLine = word
        elif leadingSpaces + visibleLen(currentLine) + 1 + visibleLen(word) <= width:
          currentLine &= " " & word
        else:
          if isFirst:
            outLines.add(lineIndent & currentLine)
            isFirst = false
          else:
            outLines.add(indentStr & lineIndent & currentLine)
          currentLine = word
      if currentLine.len > 0:
        if isFirst:
          outLines.add(lineIndent & currentLine)
          isFirst = false
        else:
          outLines.add(indentStr & lineIndent & currentLine)

  result = outLines.join("\n")
