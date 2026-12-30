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
 - A partial-lossless HEVC render no longer fails with "Could not write packet: Invalid argument" where a copied GOP meets encoded frames.
 - A source joined from differently encoded parts, such as one without B-frames and one with, renders instead of failing. Every frame of it is encoded.
 - Audio that starts after the video, or has a gap, stays in sync. Its frames were laid end to end, so renders, `--edit audio` levels and `whisper` transcripts ran early from that point.
 - A source with more than eight audio channels no longer crashes on a sample rate change or a speed effect.
 - 8-bit audio renders instead of failing.
 - A source with an odd width or height renders at the even size below it. A zoom with a transition crashed, and FFV1 refused the frames.
 - A centered transition into a clip that starts at the beginning of its source holds the source's first frame for the missing lead-in. A constant-speed clip played early, and a speed ramp failed with "Cannot seek backward".
 - A frame hold keeps its frame when a transition or a cut moves its clip's start.
 - A clip sequence's numbered files, a subtitle sidecar and the OTIO background image can no longer overwrite an input. A sidecar that would replace another of the source's sidecars takes its `_ALTERED` name.
 - A URL whose query tells its videos apart, as in `watch.php?v=2`, no longer reuses another video's download. A download that fails no longer deletes the file it would have replaced.
 - A v3 timeline whose clips aren't listed in start order renders whole, instead of ending at its last listed clip. Clips that overlap on one track are an error.
 - A huge time in a v3, v2, v1, FCPXML or FCP7 timeline is an error instead of an integer overflow.
 - A drop-frame EDL is an error at any frame rate but 29.97 and 59.94 fps, where it was miscounted.
 - The Premiere export gives each audio clip its own file's source track. It was right only when layer i held stream i of a single file.
 - The Resolve exports name split audio tracks after the whole file name, so `shot.mov` and `shot.mkv` in one folder no longer share them.
 - The FCPXML export reads a source's start timecode at the source's frame rate. A 60 fps source on a 30 fps timeline got the wrong start, or failed with "Frame count 45 exceeds timecode fps 30". A timecode that can't be read is a warning.
 - The FCPXML export labels PQ video as PQ instead of HLG.
 - The Kdenlive export plays a clip with several speed effects at their product, not at the first one.
 - A timeline export cut short by a full disk is an error instead of an empty file reported as written.
 - `levels --edit word:` finds a word that ends in punctuation or starts with a non-ASCII letter, as `--edit word:` does.
 - `whisper` reports a transcript it could not write instead of ending with an unhandled exception.
 - `--fragmented` with a WebP output no longer fails.

## Misc.
 - The MP3 encoder is now flame.
 - Upgrade dav1d to 1.6.0 and libvpl to 2.18.0.

