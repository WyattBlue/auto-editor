# 31.11.0

## Major
 -

## Features
 - `text` and `burn` take `weight=` to draw a family's face of that weight, and `face=` to pick one face out of a font file that holds several, by its style, full name, or index from 0. `face=` is the way to a condensed face, and a `.ttc` no longer only ever draws its first face.
 - `whisper` loads parakeet models whose encoder has biases, such as [ggml-parakeet-tdt_ctc-0.6b-ja-q8_0](https://huggingface.co/wyattblue/ggml-parakeet-tdt_ctc-0.6b-ja-q8_0)

## Performance
 - Partial-lossless rendering copies in more edits: starting an encode is costed at what it takes instead of a whole GOP, so an edit that keeps a quarter of a long-GOP source is no longer rendered in full.
 - Partial-lossless rendering decodes a GOP once however many times it is cut, and threads its encoder as a full render does: an edit with 190 cuts renders 23% faster.
 - A timeline with several masked layers renders about 2x faster: a matte is kept for each `mask` and `confine` on screen ikstead of one for all, and rectangles and ellipses are drawn directly.
 - Two or more effects in a frame, as a chain like `blur:4,brightness:0.2` or effects on several layers, each keep their filter graph across frames: that chain on example.mp4 renders 2.3x faster.
 - Finding an input's length reads the file's tail and skips the streams it doesn't need, once per edit: `--edit none --preview` of a 1.9 GB mp4 takes about 90% less time.
 - Reading subtitles skips the other streams. On a 1.9 GB mp4, `subdump` takes 87% less time and `--edit subtitle` 63% less.
 - Matroska sources skip a discarded track's blocks without reading them. On a 1.9 GB mkv, `--edit audio` takes 35% less time and `--edit subtitle` 43% less.

## Fixes
 - Partial-lossless rendering no longer inflates a low-bitrate source: re-encoded spans were given at least 1 Mbps, so example.mp4's default edit was 570 KB and is now 417 KB.
 - A `mask` or `confine` rectangle or ellipse feathers by the width asked for; it was about a seventh narrower.
 - `whisper` ends a full segment at a pause instead of mid-word, and `--queue` defaults to 120 with parakeet models.
 - A bottom clip with a `pos` is placed there instead of filling the frame.
 - `deesser`, `brighthue`, and the keyers' `similar` and `blend` reject values outside their ranges instead of clamping them.

# Misc.
 - Upgrade to whisper.cpp 1.9.6, newer nv-codec-headers, AMF, alsa-lib and harfbuzz.
 - Source builds with Nim 2.2.2 again.
