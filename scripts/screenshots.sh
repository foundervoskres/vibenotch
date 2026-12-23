#!/bin/bash
# Regenerates docs/images/*.png from demo data (made-up chats, metrics and ports) on a neutral
# backdrop. Only the area of VibeNotch's own window is captured, and every image is checked to
# contain the demo backdrop — so nothing from the real screen can end up in the repository.
# Requires a Mac with a notch, the app built (make app) and Screen Recording permission for the terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build.noindex/VibeNotch.app/Contents/MacOS/VibeNotch
OUT=docs/images
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT   # it holds a shot of the whole screen
mkdir -p "$OUT"

pkill -f "VibeNotch.app/Contents/MacOS/VibeNotch" 2>/dev/null || true
sleep 0.5

WIN_W=1360   # the notch window: 680 pt wide, centred, at the top (Retina pixels)

# shoot <name> <height px> <app args>; WAIT=s waits longer for an event, TOP=px takes a strip lower in the panel.
shoot() {
  local name=$1 height=$2; shift 2
  "$APP" "$@" --backdrop --display-mode=notch -AppleLanguages '(en)' >/dev/null 2>&1 &
  local pid=$!
  sleep "${WAIT:-4}"   # a shot of an event waits for it
  screencapture -x "$TMP/full.png"
  local screen_w
  screen_w=$(sips -g pixelWidth "$TMP/full.png" | awk '/pixelWidth/ {print $2}')
  local X=$(( (screen_w - WIN_W) / 2 ))
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  sips -c "$height" "$WIN_W" --cropOffset "${TOP:-0}" "$X" "$TMP/full.png" --out "$OUT/$name.png" >/dev/null
  # Guard: the top-left pixel must be the demo backdrop (blue-violet), never the real screen.
  local rgb
  rgb=$(ffmpeg -loglevel error -i "$OUT/$name.png" -vf "crop=1:1:4:4" -f rawvideo -pix_fmt rgb24 - | od -An -tu1 | xargs)
  set -- $rgb
  if ! { [ "$3" -gt "$1" ] && [ "$3" -gt 150 ] && [ "$1" -lt 150 ]; }; then
    rm -f "$OUT/$name.png"
    echo "error: $name.png does not show the demo backdrop (pixel $rgb) — deleted" >&2
    exit 1
  fi
  echo "ok: $OUT/$name.png"
}

shoot hero 980 --demo film expanded -expandedParents '("claude-code:r4")'
shoot plan 620 --demo film expanded -expandedParents '("claude-code:r1")'
TOP=420 shoot background 236 --demo film expanded -expandedParents '("claude-code:r4")'
shoot collapsed 140 --demo hero -panelPinned NO
WAIT=6 shoot done 300 --demo hero done -panelPinned NO
shoot permission 300 --demo permission -panelPinned NO
shoot question 300 --demo question -panelPinned NO
shoot expanded 1000 --demo hero expanded -expandedParents '("claude-code:r4")'   # docs/brand/social-preview.svg
shoot schedule 1400 --demo hero schedule
shoot mac 1500 --demo hero mac
