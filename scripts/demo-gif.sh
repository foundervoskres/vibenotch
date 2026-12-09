#!/bin/bash
# Records docs/images/demo.gif from demo data on the demo backdrop: the closed notch, the panel opening,
# the schedule, the Mac, closing. Only the area of VibeNotch's own window is recorded, and frames are checked to show the demo
# backdrop — so nothing from the real screen can end up in the repository.
# Requires a Mac with a notch, the app built (make app), ffmpeg and Screen Recording permission for the terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build.noindex/VibeNotch.app/Contents/MacOS/VibeNotch
OUT=docs/images/demo.gif
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pkill -f "VibeNotch.app/Contents/MacOS/VibeNotch" 2>/dev/null || true
sleep 0.5

# The notch window: 680 × 760 pt, centred at the top. The panel opens 2.5 s
# after launch, shows the schedule, then the Mac, and closes 6 s later.
W=680 H=760
screencapture -x "$TMP/screen.png"   # only to measure the main screen (Retina: 2 px per pt); deleted on exit
screen_w=$(( $(sips -g pixelWidth "$TMP/screen.png" | awk '/pixelWidth/ {print $2}') / 2 ))
rm "$TMP/screen.png"
X=$(( (screen_w - W) / 2 ))

# The recording shows the pointer: move it to the left edge, below the recorded area.
osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); $.CGWarpMouseCursorPosition({x: 12, y: 700})' >/dev/null

"$APP" --demo hero showcase --backdrop --display-mode=notch -AppleLanguages '(en)' -panelPinned NO -expandedParents '("claude-code:r4")' >/dev/null 2>&1 &
pid=$!
sleep 1.4
screencapture -x -v -V 9 -R "$X,0,$W,$H" "$TMP/rec.mov"
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true

# Guard: the corners of frames across the recording must be the demo backdrop (blue-violet), top and bottom.
for at in 0.1 3 6 8.8; do for corner in "4:4" "4:ih-6" "iw-6:ih-6"; do
  rgb=$(ffmpeg -loglevel error -ss "$at" -i "$TMP/rec.mov" -frames:v 1 -vf "crop=2:2:${corner}" -f rawvideo -pix_fmt rgb24 - | head -c 3 | od -An -tu1 | xargs)
  set -- $rgb
  # Blue clearly above red: the backdrop's blue-violet at any corner; a grey or dark window fails.
  if ! { [ "$3" -gt $(( $1 + 15 )) ] && [ "$3" -gt 150 ]; }; then
    echo "error: the recording does not show the demo backdrop (pixel $rgb at ${at}s, corner $corner) — nothing written" >&2
    exit 1
  fi
done; done

# 680 px wide, 30 fps, one shared palette, looping.
ffmpeg -loglevel error -y -i "$TMP/rec.mov" \
  -vf "fps=30,scale=680:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle" \
  -loop 0 "$OUT"
echo "ok: $OUT ($(du -h "$OUT" | cut -f1))"
