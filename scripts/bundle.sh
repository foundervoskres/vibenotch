#!/bin/sh
# Builds build.noindex/VibeNotch.app from the Swift package. Works with Xcode or Command Line Tools alone.
set -eu
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
swift build -c "$CONFIG" --product VibeNotch
swift build -c "$CONFIG" --product vibenotch-hook
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
APP=build.noindex/VibeNotch.app   # .noindex: Spotlight does not list this copy next to the installed one
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/VibeNotch" "$APP/Contents/MacOS/VibeNotch"
cp "$BIN/vibenotch-hook" "$APP/Contents/MacOS/vibenotch-hook"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/Assets.car "$APP/Contents/Resources/"
# Ad-hoc signature so macOS runs it locally; scripts/release.sh signs for distribution (Developer ID).
sign() { codesign --force --sign - --options runtime "$1"; }
sign "$APP/Contents/MacOS/vibenotch-hook"
sign "$APP"
echo "Built $APP"
