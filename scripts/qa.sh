#!/bin/bash
# `make qa`: an end-to-end run of the release app, which drives
# itself (`--qa`) through the scenarios and writes build.noindex/qa-report/report.md with screenshots of its own
# window. It runs isolated from the real VibeNotch, which keeps running: its own bundle id (own settings),
# its own folder for the socket and for made-up Claude and Codex files. Its panel covers the real notch for
# the run (macOS does not redraw a covered window) and never takes the mouse, the keyboard or the focus.
set -u
cd "$(dirname "$0")/.."
OUT="$PWD/build.noindex/qa-report"
rm -rf "$OUT"; mkdir -p "$OUT"
ROOT=$(cd "$(mktemp -d /tmp/vnqa.XXXXXX)" && pwd -P)
QA_APP="$ROOT/VibeNotchQA.app"
QA_ID=io.github.foundervoskres.VibeNotch.qa

cleanup() {
    [ -n "${QA_PID:-}" ] && kill "$QA_PID" 2>/dev/null
    rm -rf "$ROOT"
    defaults delete "$QA_ID" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$QA_ID.plist"
}
trap cleanup EXIT

cp -R build.noindex/VibeNotch.app "$QA_APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $QA_ID" "$QA_APP/Contents/Info.plist"
codesign --force --deep --sign - "$QA_APP" >/dev/null 2>&1

VIBENOTCH_ROOT="$ROOT" VIBENOTCH_QA_OUT="$OUT" \
    "$QA_APP/Contents/MacOS/VibeNotch" --qa --display-mode=notch &
QA_PID=$!
# Never longer than 2 minutes. Its output goes nowhere: the `sleep` outlives the run, and holding the
# pipe would keep `make qa | grep …` waiting for it.
( sleep 120; kill "$QA_PID" 2>/dev/null ) >/dev/null 2>&1 &
WATCH=$!
wait "$QA_PID"; CODE=$?
kill "$WATCH" 2>/dev/null; wait "$WATCH" 2>/dev/null
QA_PID=""
[ $CODE -eq 0 ] || CODE=1
exit $CODE
