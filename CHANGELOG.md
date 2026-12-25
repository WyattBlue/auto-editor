# 31.13.1

## Major
 -

## Features
 - `--frame-rate` (`-r`, `-fps`) sets the rendered video's rate apart from the time base. The cuts stay where they are, and effects and transitions animate at the video's rate.
 - Add `--frame-rate vfr`. Each source frame shows once, at its own time, instead of being fit to a constant rate. A sped up clip skips frames closer than a timeline frame, and anything animated is drawn once a timeline frame. Needs a container that holds a variable frame rate.

## Performance
 -

## Fixes
 - `--stats` works on a timeline file without `--output`.
 - `--stats` no longer counts cuts inside a sped up clip where nothing was cut, and counts each input's cuts on their own.

## Misc.
 - The MP3 encoder is now flame.

