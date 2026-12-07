# 31.12.0

## Major
 -

## Features
 - Add `--intro-margin` and `--outro-margin`. They set how much to keep before the first loud section and after the last one, in place of `--margin` there.
 - H.264 in mp4 and mov from libx264 marks the B frames a player can drop, which makes scrubbing smoother.

## Performance
 - Animated `brightness` and `opacity`, overlays, `mask`, `confine` and the keyers keep their filter graphs from frame to frame instead of building them per frame: effect-heavy timelines render 1.5x to 4x faster.
 - An overlay placed at a fraction of a pixel, as a moving one is on most frames, is shifted about 2x to 3x faster.
 - Partial-lossless rendering takes H.264 and VP9 sources in any pixel format the encoder takes, not only yuv420p.
 - Decoding up to a far-off frame skips the frames no other frame is predicted from.
 - Reading a v3 timeline is about 5x faster and writing one about 3x, as each effect group is parsed and written once however many clips share it.
 - Loudness normalization copies its output less.

## Fixes
 - `whisper` no longer repeats earlier lines or returns a short utterance as one long, nearly empty cue. Silence between utterances is left out of each segment, and `--prompt` now applies to every segment.
 - `whisper` no longer loses whole sentences with the Japanese parakeet model, which goes blank over a long segment or one with pauses in it. It now gets 8 second segments; other parakeet models keep 120.
 - A filename is taken as written. One with `%d` in it, like `shot%d.png`, was read as an image sequence, and one with a colon could be read as a protocol or fail to open. Both now work as inputs and outputs. A `%d` pattern no longer opens an image sequence.
 - `cache clean` reports a directory it can't remove instead of exiting quietly.

## Misc.
 - Now accepts a new type of license key that uses ML-DSA-65.
 - `--license-key` and `AE_PRIVATE_LK` now support using `@` to reference a file. That file can have single line comments with `#`

