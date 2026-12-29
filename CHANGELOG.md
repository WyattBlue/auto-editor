# 31.13.1

## Major
 -

## Features
 - `--frame-rate` (`-r`, `-fps`) sets the rendered video's rate apart from the time base. The cuts stay where they are, and effects and transitions animate at the video's rate.
 - Add `--frame-rate vfr`. Each source frame shows once, at its own time, instead of being fit to a constant rate. A sped up clip skips frames closer than a timeline frame, and anything animated is drawn once a timeline frame. Needs a container that holds a variable frame rate.
 - Neighboring actions are simplified. A doubled `invert`, `hflip` or `vflip` is dropped, and a `contrast`, `saturation` or `brighthue` given again compounds into one pass instead of the later value replacing the earlier: `contrast:1.2,contrast:1.5` is `contrast:1.8`.

## Performance
 - A render with transitions is still copied losslessly away from them, where before any transition at a cut meant encoding every frame. A video with only an opening fade renders 2x faster.
 - `blackdetect` is 30% faster.
 - Timeline exports probe each source once, instead of two or three times.

## Fixes
 - `--stats` works on a timeline file without `--output`.
 - `--stats` no longer counts cuts inside a sped up clip where nothing was cut, and counts each input's cuts on their own.
 - A transition at the very start or end of a video is no longer dropped by a partial-lossless render.
 - `--edit audio` uses the levels `levels --edit audio` reports. On some files it read them after a seek, which loses the first audio packets, and the two shared a cache entry.
 - `--edit motion` and `--edit blackdetect` no longer see a paletted AVI as black.
 - The `resolve` and `resolve-fcp7` exports no longer crash on a clip with no source or zero speed on a second or later audio stream.
 - A timeline written with `brighthue`, `contrast` and `saturation` side by side reads back, instead of failing with "Unknown action".
 - An export of a timeline with several sources lists them in the same order every run.
 - A huge `--scale` is an error instead of wrapping to a 2x2 video, and `--scale` must be greater than 0.
 - The `v1` and `v2` exports no longer crash on an audio-only input with an added picture layer.
 - `whisper` on an x86-64 CPU without AVX2 gives an error instead of dying with "Illegal instruction".
 - A `:mic` recording that fails to transcode is kept, and the error says where. Recording to `aac` on Linux no longer fails with "Unsupported channel layout".
 - A partial-lossless render of some OBS recordings no longer fails with "Could not write packet: Invalid argument" (#1299).

## Misc.
 - The MP3 encoder is now flame.
 - Upgrade dav1d to 1.6.0 and libvpl to 2.18.0.

