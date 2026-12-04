# 31.11.1

## Major
 -

## Features
 - 

## Performance
 - Animated `brightness` and `opacity`, overlays, `mask`, `confine` and the keyers keep their filter graphs from frame to frame instead of building them per frame: effect-heavy timelines render 1.5x to 4x faster.
 - An overlay placed at a fraction of a pixel, as a moving one is on most frames, is shifted about 2x to 3x faster.
 - Partial-lossless rendering takes H.264 and VP9 sources in any pixel format the encoder takes, not only yuv420p.
 - Decoding up to a far-off frame skips the frames no other frame is predicted from.
 - Reading a v3 timeline is about 5x faster and writing one about 3x, as each effect group is parsed and written once however many clips share it.
 - Loudness normalization copies its output less.

## Fixes
 - A filename is taken as written. One with `%d` in it, like `shot%d.png`, was read as an image sequence, and one with a colon could be read as a protocol or fail to open. Both now work as inputs and outputs.
 - `cache clean` reports a directory it can't remove instead of exiting quietly.

# Misc.
 -
