## Writes JSON a piece at a time, laid out exactly as std/json's `pretty`
## lays out the whole document, so one too big to hold as a tree or as a
## string never has to be held.

import std/[json, strutils]
import ./paths

type JsonWriter* = object
  f: File
  buf: string
  indent: int
  counts: seq[int] # how many items each open container holds so far

const flushSize = 1 shl 16

proc openJsonWriter*(path: string, indent = 4): JsonWriter {.raises: [IOError].} =
  ## `path` may be "-", for stdout.
  result = JsonWriter(indent: indent)
  if path == "-":
    result.f = stdout
  elif not open(result.f, path, fmWrite):
    raise newException(IOError, "cannot open: " & path)

proc flush(w: var JsonWriter) {.raises: [IOError].} =
  if w.buf.len > 0:
    w.f.write w.buf
    w.buf.setLen 0

# Three quarters of a deeply nested document is indentation, so a line's is
# copied in one piece.
const blank = "\n" & ' '.repeat(255)

proc newline(buf: var string, n: int) {.inline.} =
  ## Ends the line and indents the next by `n` spaces.
  let at = buf.len
  let take = min(n + 1, blank.len)
  buf.setLen at + take
  copyMem(addr buf[at], cstring(blank), take)
  for _ in take ..< n + 1: buf.add ' '

proc addString(buf: var string, s: string) =
  # Nearly every key and value needs no escaping and is added whole;
  # `escapeJson` adds a character at a time.
  for c in s:
    if c < ' ' or c in {'"', '\\'}:
      escapeJson(s, buf)
      return
  buf.add '"'
  buf.add s
  buf.add '"'

proc addNode(buf: var string, node: JsonNode, indent, at: int) =
  ## `node` as `pretty` writes it where its line is indented `at` spaces.
  case node.kind
  of JObject:
    if node.len == 0:
      buf.add "{}"
    else:
      buf.add '{'
      var first = true
      for key, val in node.pairs:
        if not first: buf.add ','
        first = false
        buf.newline at + indent
        buf.addString key
        buf.add ": "
        buf.addNode(val, indent, at + indent)
      buf.newline at
      buf.add '}'
  of JArray:
    if node.len == 0:
      buf.add "[]"
    else:
      buf.add '['
      for i in 0 ..< node.len:
        if i > 0: buf.add ','
        buf.newline at + indent
        buf.addNode(node[i], indent, at + indent)
      buf.newline at
      buf.add ']'
  of JString:
    # One made by parsing with `rawNumbers` would go unquoted; none is here.
    buf.addString node.getStr
  else:
    buf.toUgly node

proc next(w: var JsonWriter) =
  ## Starts the next item of the open container, if there is one.
  if w.counts.len > 0:
    if w.counts[^1] > 0: w.buf.add ','
    inc w.counts[^1]
    w.buf.newline w.counts.len * w.indent

proc key(w: var JsonWriter, name: string) =
  w.next()
  w.buf.addString name
  w.buf.add ": "

proc close(w: var JsonWriter, bracket: char) {.raises: [IOError].} =
  # An empty container is written closed on its own line, as `pretty` does.
  if w.counts.pop() > 0:
    w.buf.newline w.counts.len * w.indent
  w.buf.add bracket
  if w.buf.len >= flushSize: w.flush()

proc beginObject*(w: var JsonWriter) =
  ## An object as the document, or as the next item of the open array.
  w.next()
  w.buf.add '{'
  w.counts.add 0

proc beginObject*(w: var JsonWriter, name: string) =
  ## An object as field `name` of the open object.
  w.key name
  w.buf.add '{'
  w.counts.add 0

proc beginArray*(w: var JsonWriter, name: string) =
  ## An array as field `name` of the open object.
  w.key name
  w.buf.add '['
  w.counts.add 0

proc endObject*(w: var JsonWriter) {.raises: [IOError].} = w.close '}'
proc endArray*(w: var JsonWriter) {.raises: [IOError].} = w.close ']'

proc add*(w: var JsonWriter, node: JsonNode) {.raises: [IOError].} =
  ## `node` as the next item of the open array.
  w.next()
  w.buf.addNode(node, w.indent, w.counts.len * w.indent)
  if w.buf.len >= flushSize: w.flush()

proc addFields*(w: var JsonWriter, obj: JsonNode) {.raises: [IOError].} =
  ## Each field of `obj` as a field of the open object.
  for name, val in obj.pairs:
    w.key name
    w.buf.addNode(val, w.indent, w.counts.len * w.indent)
  if w.buf.len >= flushSize: w.flush()

proc finish*(w: var JsonWriter) {.raises: [IOError].} =
  ## Writes what is left and closes the file. Stdout gets the line end an
  ## `echo` would give it.
  let f = w.f
  w.f = nil
  if f == stdout:
    w.buf.add '\n'
    f.write w.buf
    f.flushFile()
  else:
    try:
      f.write w.buf
    except IOError:
      f.close()
      raise
    f.closeChecked()

proc abandon*(w: var JsonWriter) {.raises: [].} =
  ## Closes the file of a document that won't be finished.
  if w.f != nil and w.f != stdout: w.f.close()
  w.f = nil

proc writeJson*(path: string, node: JsonNode, indent = 2) {.raises: [IOError].} =
  ## `pretty(node, indent)` written to `path`, without holding it as a string.
  var w = openJsonWriter(path, indent)
  try:
    w.add node
    w.finish()
  except IOError:
    w.abandon()
    raise
