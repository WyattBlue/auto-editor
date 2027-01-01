## An XML tree for the editor exporters and the FCP7 importer. std/xmltree
## stores each element's attributes in a StringTable that starts at 64 slots
## (~4 KB), which dominates memory on large timelines; a seq of pairs costs only
## what it holds. Output matches xmltree's `$` except that attributes keep
## insertion order.

import std/[strutils, tables]
import std/macros except error
import ../log
import ../lib/[numparse, paths, xmllexer]

type
  XmlAttributes* = seq[(string, string)]

  XmlNodeKind* = enum
    xnElement
    xnText
    xnVerbatimText # written without escaping

  # A tree, never a cycle: acyclic spares ORC tracking every node as a
  # possible cycle root, which costs more than parsing on large imports.
  XmlNode* {.acyclic.} = ref object
    kind*: XmlNodeKind
    # An element's text up to its first child is kept in the element, which
    # spares a leaf its text node and the seq to hold it.
    hasLead: bool
    str: string # the element name, or a text node's text
    lead: string
    attrs*: XmlAttributes
    children: seq[XmlNode]

func newElement*(tag: sink string): XmlNode {.inline.} =
  XmlNode(str: tag)

func newText*(text: sink string): XmlNode {.inline.} =
  XmlNode(kind: xnText, str: text)

func newVerbatimText*(text: sink string): XmlNode {.inline.} =
  XmlNode(kind: xnVerbatimText, str: text)

func newXmlTree*(tag: sink string, children: openArray[XmlNode],
    attrs: sink XmlAttributes = @[]): XmlNode {.inline.} =
  XmlNode(str: tag, attrs: attrs, children: @children)

template toXmlAttributes*(pairs: untyped): XmlAttributes =
  # A template, so a literal's values are moved into the seq, not copied.
  @pairs

func add*(parent, child: XmlNode) {.inline.} =
  parent.children.add child

func addText*(parent: XmlNode, text: sink string) =
  ## Adjacent runs are joined, and "" still counts as text: it makes
  ## `<a></a>` of what would be `<a />`.
  if parent.children.len == 0:
    if parent.hasLead: parent.lead.add text
    else:
      parent.lead = text
      parent.hasLead = true
  elif parent.children[^1].kind == xnText:
    parent.children[^1].str.add text
  else:
    parent.children.add newText(text)

func len*(n: XmlNode): int {.inline.} =
  ## The number of children.
  n.children.len

func tag*(n: XmlNode): lent string {.inline.} =
  n.str

func isLeaf(n: XmlNode): bool {.inline.} =
  ## Whether `n` is an element holding at most text.
  n.kind == xnElement and n.children.len == 0

func trimmed(s: string): Slice[int] {.inline.} =
  result = 0 .. s.high
  while result.a <= result.b and s[result.a] in Whitespace: inc result.a
  while result.b >= result.a and s[result.b] in Whitespace: dec result.b

iterator items*(n: XmlNode): lent XmlNode =
  for i in 0 ..< n.children.len:
    yield n.children[i]

let noAttr = ""

func attr*(n: XmlNode, name: string): lent string =
  ## The value of attribute `name`, or "" if `n` has none.
  for i in 0 ..< n.attrs.len:
    if n.attrs[i][0] == name: return n.attrs[i][1]
  {.cast(noSideEffect).}:
    result = noAttr

func innerText*(n: XmlNode): string =
  ## The text of `n` and everything under it, in document order.
  if n.kind != xnElement: return n.str
  result = n.lead
  for c in n.children:
    result.add c.innerText

func trimmedText*(n: XmlNode): string =
  ## `innerText` without the whitespace around it.
  if not n.isLeaf: return n.innerText.strip()
  let at = trimmed(n.lead)
  n.lead.substr(at.a, at.b)

func trimmedTextIs*(n: XmlNode, s: string): bool =
  if not n.isLeaf: return n.innerText.strip() == s
  let at = trimmed(n.lead)
  at.len == s.len and (s.len == 0 or
    equalMem(addr n.lead[at.a], addr s[0], s.len))

func trimmedInt*(n: XmlNode, v: var BiggestInt): bool =
  ## Reads the whole of `trimmedText` as an integer, if it is one.
  if not n.isLeaf: return toBiggestInt(n.innerText.strip(), v)
  let at = trimmed(n.lead)
  at.len > 0 and toBiggestInt(n.lead.toOpenArray(at.a, at.b), v)

macro `<>`*(x: untyped): untyped =
  ## `<>tag(key = value, child)` builds an element, as in std/xmltree.
  if x.kind != nnkCall:
    return newCall(bindSym"newXmlTree", toStrLit(x), newNimNode(nnkBracket))
  var children = newNimNode(nnkBracket)
  var attrs = newNimNode(nnkBracket)
  for i in 1 ..< x.len:
    if x[i].kind == nnkExprEqExpr:
      attrs.add newTree(nnkTupleConstr, newStrLitNode($x[i][0]), x[i][1])
    else:
      children.add x[i]
  result = newCall(bindSym"newXmlTree", newStrLitNode($x[0]), children)
  if attrs.len > 0:
    result.add newCall(bindSym"toXmlAttributes", attrs)

type XmlWriter = object
  f: File # nil when only building a string
  buf: string

const flushSize = 1 shl 16

proc addRun(buf: var string, s: string, first, last: int) {.inline.} =
  ## `s[first .. last]`, which may be empty.
  let n = last - first + 1
  if n > 0:
    let at = buf.len
    buf.setLen at + n
    copyMem(addr buf[at], unsafeAddr s[first], n)

# Most text has nothing to escape, so what lies between the characters that
# do is added a run at a time; adding each character costs several times more.
template addEscapedRuns(buf: var string, s: string, special: set[char],
    escape: untyped) =
  var start = 0
  for i in 0 ..< s.len:
    let c {.inject.} = s[i]
    if c in special:
      buf.addRun(s, start, i - 1)
      start = i + 1
      escape

  buf.addRun(s, start, s.high)

# XML 1.0 has no way to write the control characters other than tab, line
# feed and carriage return, escaped or not: a file holding one doesn't open.
const unwritable = {'\x00'..'\x08', '\x0b', '\x0c', '\x0e'..'\x1f'}

proc addEscaped(buf: var string, s: string) =
  addEscapedRuns(buf, s, unwritable + {'<', '>', '&', '"', '\''}):
    case c
    of '<': buf.add "&lt;"
    of '>': buf.add "&gt;"
    of '&': buf.add "&amp;"
    of '"': buf.add "&quot;"
    of '\'': buf.add "&apos;"
    else: discard

proc addEscapedAttr(buf: var string, s: string) =
  # A parser turns a literal tab, line feed or carriage return in an attribute
  # value into a space, so those are written as character references.
  addEscapedRuns(buf, s, unwritable + {'<', '>', '&', '"', '\t', '\n', '\r'}):
    case c
    of '<': buf.add "&lt;"
    of '>': buf.add "&gt;"
    of '&': buf.add "&amp;"
    of '"': buf.add "&quot;"
    of '\t': buf.add "&#9;"
    of '\n': buf.add "&#10;"
    of '\r': buf.add "&#13;"
    else: discard

func hasText(n: XmlNode): bool =
  if n.hasLead: return true
  for c in n.children:
    if c.kind != xnElement: return true
  false

const spaces = "                                                                                "

proc addIndent(buf: var string, indent: int, addNewLines: bool) =
  if addNewLines:
    buf.add '\n'
  buf.addRun(spaces, 0, min(indent, spaces.len) - 1)
  for _ in spaces.len + 1 .. indent:
    buf.add ' '

proc write(w: var XmlWriter, n: XmlNode, indent: int, addNewLines,
    lastNodeIsText: bool) {.raises: [IOError].} =
  # Mirrors xmltree's layout: an element holding text keeps all its children on
  # one line, and indentation stops growing at 80 columns.
  case n.kind
  of xnText:
    w.buf.addEscaped n.str
    return
  of xnVerbatimText:
    w.buf.add n.str
    return
  of xnElement: discard
  if indent > 0 and not lastNodeIsText:
    w.buf.addIndent(indent, addNewLines)
  let inline = n.hasText
  let addNewLines = addNewLines and not inline

  w.buf.add '<'
  w.buf.add n.str
  for (key, val) in n.attrs:
    w.buf.add ' '
    w.buf.add key
    w.buf.add "=\""
    w.buf.addEscapedAttr val
    w.buf.add '"'
  if n.children.len == 0 and not n.hasLead:
    w.buf.add " />"
    return
  w.buf.add '>'
  w.buf.addEscaped n.lead

  let indentNext = if inline: indent else: min(indent + 2, max(indent, 80))
  var lastNodeIsText = n.hasLead
  for c in n.children:
    w.write(c, indentNext, addNewLines, lastNodeIsText)
    lastNodeIsText = c.kind != xnElement
  if not inline:
    w.buf.addIndent(indent, addNewLines)
  w.buf.add "</"
  w.buf.add n.str
  w.buf.add '>'

  if w.f != nil and w.buf.len >= flushSize:
    w.f.write w.buf
    w.buf.setLen 0

proc `$`*(n: XmlNode): string =
  var w = XmlWriter()
  try:
    w.write(n, 0, true, false)
  except IOError:
    discard # unreachable: nothing is written to a file without one
  w.buf

proc writeXml*(root: XmlNode, output: string) {.raises: [AutoEditorError].} =
  ## Streams `root` to `output` with an XML declaration, or to stdout without
  ## one when `output` is "-".
  if output == "-":
    try:
      var w = XmlWriter(f: stdout)
      w.write(root, 0, true, false)
      w.buf.add '\n'
      stdout.write w.buf
      stdout.flushFile()
    except IOError:
      error "Cannot write to stdout"
    return
  var f: File
  if not open(f, output, fmWrite):
    error "Cannot write to: " & output
  try:
    var w = XmlWriter(f: f)
    w.buf.add "<?xml version='1.0' encoding='utf-8'?>\n"
    w.write(root, 0, true, false)
    f.write w.buf
  except IOError:
    f.close()
    error "Cannot write to: " & output
  try: f.closeChecked()
  except IOError: error "Cannot write to: " & output

# As in std/xmlparser: deeper documents could exhaust the stack.
const xmlMaxDepth = 256

type
  XmlReader = object
    x: XmlLexer
    errors: seq[string]
    tags: seq[string] # literals: a copy shares their storage
    tagIds: Table[string, int]
    tooDeep: bool # nesting passed xmlMaxDepth; every level stops reading

proc parseElement(r: var XmlReader, depth: int): XmlNode
    {.raises: [IOError].}

template addError(r: var XmlReader, msg: string) =
  # Only the first error is reported, and `errorMsg` rereads the file up to
  # the error, so a template skips that for the rest of a broken document.
  if r.errors.len == 0:
    r.errors.add msg

proc parseChildren(r: var XmlReader, n: XmlNode, depth: int)
    {.raises: [IOError].} =
  if depth > xmlMaxDepth:
    r.addError errorMsg(r.x, "elements nested deeper than " &
      $xmlMaxDepth & " levels")
    r.tooDeep = true
  while not r.tooDeep:
    case r.x.kind
    of xmlElementEnd:
      if r.x.elementName == n.str:
        r.x.next()
      else:
        r.addError errorMsg(r.x, "</" & n.str & "> expected")
      return
    of xmlEof:
      r.addError errorMsg(r.x, "</" & n.str & "> expected")
      return
    of xmlCharData, xmlWhitespace, xmlCData:
      n.addText r.x.charData
      r.x.next()
    of xmlEntity:
      # As in std/xmltree's innerText, an unknown entity reads as its name.
      n.addText r.x.entityName
      r.x.next()
    of xmlComment, xmlPI, xmlSpecial:
      r.x.next()
    of xmlError:
      r.addError errorMsg(r.x)
      r.x.next()
    of xmlElementStart, xmlElementOpen:
      n.children.add r.parseElement(depth)
    of xmlAttribute, xmlElementClose:
      r.addError errorMsg(r.x, "<some_tag> expected")
      r.x.next()

proc parseElement(r: var XmlReader, depth: int): XmlNode
    {.raises: [IOError].} =
  let id = r.tagIds.getOrDefault(r.x.elementName, -1)
  result = newElement(if id >= 0: r.tags[id] else: r.x.elementName)
  if r.x.kind == xmlElementOpen:
    r.x.next()
    while true:
      case r.x.kind
      of xmlAttribute:
        result.attrs.add (r.x.attrKey, r.x.attrValue)
        r.x.next()
      of xmlElementClose:
        r.x.next()
        break
      of xmlError:
        r.addError errorMsg(r.x)
        r.x.next()
        break
      else:
        r.addError errorMsg(r.x, "'>' expected")
        r.x.next()
        break
  else:
    r.x.next()
  r.parseChildren(result, depth + 1)

proc parseXmlFile*(path: string, knownTags: openArray[string] = []): XmlNode
    {.raises: [AutoEditorError].} =
  ## Reads the XML file at `path`, streaming it rather than loading it whole.
  ## CDATA reads as text; comments and processing instructions are left out.
  ## Elements named in `knownTags`, a const list, share its strings instead
  ## of each holding a copy of its name.
  var r: XmlReader
  try:
    r.x.open(path)
  except IOError:
    error "Cannot read: " & path
  for i, tag in knownTags:
    r.tags.add tag
    r.tagIds[tag] = i
  try:
    while true:
      r.x.next()
      case r.x.kind
      of xmlElementOpen, xmlElementStart:
        result = r.parseElement(0)
        break
      of xmlWhitespace, xmlSpecial, xmlPI: discard
      of xmlError:
        r.addError errorMsg(r.x)
      else:
        r.addError errorMsg(r.x, "<some_tag> expected")
        break
  except IOError:
    error "Cannot read: " & path
  finally:
    r.x.close()
  if r.errors.len > 0:
    error "Failed to parse XML: " & r.errors[0]
