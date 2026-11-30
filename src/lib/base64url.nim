import std/[base64, strutils]

func b64urlDecode*(s: string): seq[byte] =
  var padded = s.replace('-', '+').replace('_', '/')
  while padded.len mod 4 != 0:
    padded &= "="
  cast[seq[byte]](base64.decode(padded))
