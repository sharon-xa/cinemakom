#!/usr/bin/env bash
# A 4K clip (23.976 fps unless given) whose every frame shows its own number
# as 18 bars:
# a white marker, 16 bits (most significant first; mid grey 0, white 1), a
# white marker, with a 440 Hz tone, for
# measuring how video reaches the screen (docs/PLAYER.md §14):
#
#   tool/cadence_clip.sh build/cadence/numbered4k24.mp4 [seconds] [fps] [beeps]
#   tool/cadence_clip.sh build/cadence/numbered4k50.mp4 1680 50
#
# With `beeps` the sound is silence with a 30 ms 1 kHz beep starting exactly
# when every 24th frame (0, 24, 48, ...) is due, for measuring picture
# against sound (tool/av_sync.py, docs/PLAYER_PERF.md §4).
#
# fps as ffmpeg takes it: 25, 30000/1001, 50, 60. The 16-bit number wraps
# every 65536 frames (18:12 at 60 fps, 21:50 at 50): the recorded stretch,
# about 20:18-20:40, stays clear of both.
#
# Serve it with tool/serve_video.py, play it (the perf-test AppImage plays
# MEMORY_STREAM from 20:00, so the default is 28 minutes), record the
# screen, and read the recording with tool/screen_cadence.py --numbered.
# About 4 minutes on this PC, 38 MB.
set -euo pipefail
out=${1:?output file}; seconds=${2:-1680}; fps=${3:-24000/1001}
audio="sine=frequency=440:sample_rate=48000"
if [[ ${4:-} == beeps ]]; then
  audio="aevalsrc=0.8*sin(2*PI*1000*t)*lt(mod(t\,24/($fps))\,0.03):s=48000"
fi
mkdir -p "$(dirname "$out")"
ffmpeg -v error -y \
  -f lavfi -i "color=c=black:s=18x9:r=$fps,format=gray" \
  -f lavfi -i "$audio" -t "$seconds" \
  -vf "geq=lum='if(eq(X\,0)+eq(X\,17)\,235\,128+107*mod(floor(N/pow(2\,16-X))\,2))',scale=3840:2160:flags=neighbor,format=yuv420p" \
  -c:v libx264 -preset veryfast -crf 18 -g 48 -profile:v high -level 5.1 \
  -c:a aac -b:a 96k -shortest -movflags +faststart "$out"
echo "$out"
