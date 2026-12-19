# 31.12.1

## Major
 -

## Features
 - A clip with zero speed in a timeline is now a frame hold. It shows the one frame at its offset. It exports as each editor's own hold, (or as a near-zero speed as polyfill). 
 - `--output` can name a directory, existing or with a trailing slash. The output goes inside it as `<input>_ALTERED.<ext>`, instead of beside it under the directory's name.

## Performance
 - Motion analysis scales and blurs frames on every core, up to 8: about 2.7x faster on 8 cores.
 - Audio analysis on AAC input is 25% faster, and a default render 8% faster, from a faster TNS filter in the AAC decoder.
 - Seeking in AV1 skips the frames no other frame is predicted from, as it already did for other codecs: a seek-heavy 4K AV1 render is 15-20% faster.
 - Wipes, irises and other cheap transitions render are 15-35% faster. Blurs and convolutions are faster too.

## Fixes
 - Partial-lossless and HEVC output is seekable in QuickTime. HEVC is tagged `hvc1`, and x265 no longer crashes when the source's keyframes are further apart than its GOP.
 - An imported timeline is rescaled to `--frame-rate` instead of keeping its frame counts, which made a 30 fps timeline read at 60 play in half the time.
 - Clips with a speed in the `resolve` export show the same frames as the render, instead of one frame late. A frame hold there is muted.
 - Check for negative frame rates, and ones above 1000. A rate some media declares greater than 1000 is clamped.
 - A speed below 1/99999, or one that would make a clip overflow its length, is an error.

## Misc.
 - Upgrade x265 to 4.4.
