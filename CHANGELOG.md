# 31.14.1

## Major
 - Remove `resolve-fcp7` backend. Resolve never implementend a proper FCP7 XML reader (the backend had many hacks) so removing it is proper.
 - Remove deprecated options `--silent-speed` and `--video-speed`. Use `--when-inactive speed:NUM` and `--when-active speed:NUM` instead.

## Features
 -

## Performance
 - On macOS, `--edit motion` decodes H.264 and HEVC video with VideoToolbox, making analysis about 3x faster on high-bitrate files. Low-bitrate files, where the software decoder is as fast, still use it.

## Fixes
 -

## Misc.
 -

