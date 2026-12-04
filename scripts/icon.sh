#!/bin/sh
# Compiles the Liquid Glass icon (Resources/AppIcon.icon, made in Icon Composer or by hand) into
# Resources/Assets.car (macOS 26+), Resources/AppIcon.icns (macOS 14–15) and the docs PNGs.
# Needs Xcode 26+ for actool; run it only when the icon changes — the results are committed,
# so building the app still needs only the Command Line Tools.
set -eu
cd "$(dirname "$0")/.."
XCODE="${XCODE:-/Applications/Xcode.app}"
ACTOOL="$XCODE/Contents/Developer/usr/bin/actool"
OUT=$(mktemp -d)
"$ACTOOL" Resources/AppIcon.icon --compile "$OUT" \
  --app-icon AppIcon --platform macosx --minimum-deployment-target 14.0 \
  --output-partial-info-plist "$OUT/partial.plist" --output-format human-readable-text --notices --warnings
cp "$OUT/Assets.car" Resources/Assets.car
cp "$OUT/AppIcon.icns" Resources/AppIcon.icns
# Docs images: the light look, on the macOS icon grid (824 px icon on a transparent 1024 px canvas).
ICTOOL="$XCODE/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
"$ICTOOL" Resources/AppIcon.icon --export-image --output-file "$OUT/icon.png" --platform macOS \
  --rendition Default --width 824 --height 824 --scale 1 >/dev/null
sips --padToHeightWidth 1024 1024 "$OUT/icon.png" --out docs/brand/icon-1024.png >/dev/null
sips -Z 256 docs/brand/icon-1024.png --out docs/brand/icon-256.png >/dev/null
rm -rf "$OUT"
echo "Icon compiled: Resources/Assets.car, Resources/AppIcon.icns, docs/brand/icon-*.png"
