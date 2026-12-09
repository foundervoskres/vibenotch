#!/bin/bash
# Builds a release zip and updates Casks/vibenotch.rb (version + sha256). Does not publish anything:
# upload dist/VibeNotch-<version>.zip to a GitHub release tagged v<version> yourself.
#
#   scripts/release.sh 0.2.0
#
# For installs without Gatekeeper warnings, sign with Developer ID and notarize through the Apple account
# signed in to Xcode (Xcode → Settings → Accounts). Signing happens in Apple's cloud: no certificate,
# key or password on this Mac. Needs Xcode; the team id is printed on any Developer ID signature.
#   TEAM_ID=29VMH7Y32A scripts/release.sh 0.2.0
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=${1:?usage: scripts/release.sh <version>}

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" Resources/Info.plist
./scripts/bundle.sh release

if [ -n "${TEAM_ID:-}" ]; then
  export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
  WORK=$(mktemp -d)
  trap 'rm -rf "$WORK"' EXIT
  # The built app, wrapped as an Xcode archive so Xcode's distribution can sign and notarize it.
  ARCHIVE="$WORK/VibeNotch.xcarchive"
  mkdir -p "$ARCHIVE/Products/Applications"
  ditto build.noindex/VibeNotch.app "$ARCHIVE/Products/Applications/VibeNotch.app"
  ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" build.noindex/VibeNotch.app/Contents/Info.plist)
  /usr/libexec/PlistBuddy \
    -c "Add :ApplicationProperties dict" \
    -c "Add :ApplicationProperties:ApplicationPath string Applications/VibeNotch.app" \
    -c "Add :ApplicationProperties:CFBundleIdentifier string $ID" \
    -c "Add :ApplicationProperties:CFBundleShortVersionString string $VERSION" \
    -c "Add :ApplicationProperties:CFBundleVersion string 1" \
    -c "Add :ApplicationProperties:Team string $TEAM_ID" \
    -c "Add :ArchiveVersion integer 2" \
    -c "Add :Name string VibeNotch" \
    -c "Add :SchemeName string VibeNotch" \
    "$ARCHIVE/Info.plist" >/dev/null
  /usr/libexec/PlistBuddy \
    -c "Add :method string developer-id" \
    -c "Add :teamID string $TEAM_ID" \
    -c "Add :signingStyle string automatic" \
    -c "Add :destination string upload" \
    "$WORK/export.plist" >/dev/null
  # Signed with Developer ID (hardened runtime) and sent to Apple's notary service.
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/upload" \
    -exportOptionsPlist "$WORK/export.plist" -allowProvisioningUpdates -quiet
  # Notarization takes minutes (the first one for a team can take much longer): the stapled app can be
  # exported once Apple has accepted it. Waits up to an hour.
  for _ in $(seq 1 120); do
    if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$WORK/notarized" -quiet 2>/dev/null; then break; fi
    sleep 30
  done
  [ -d "$WORK/notarized/VibeNotch.app" ] || { echo "error: notarization did not finish; nothing written" >&2; exit 1; }
  rm -rf build.noindex/VibeNotch.app
  ditto "$WORK/notarized/VibeNotch.app" build.noindex/VibeNotch.app
  spctl --assess --type execute -vv build.noindex/VibeNotch.app   # what Gatekeeper will say on a user's Mac
fi

mkdir -p dist
ZIP="dist/VibeNotch-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent build.noindex/VibeNotch.app "$ZIP"

SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')
sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA\"/" Casks/vibenotch.rb
echo "Built $ZIP"
echo "sha256 $SHA (written to Casks/vibenotch.rb)"
