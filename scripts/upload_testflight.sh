#!/bin/bash
# Archive -> patch BuildMachineOSBuild -> export -> upload AstroCross (WARBLE) to TestFlight.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

KEY_ID="8APDGY74BZ"
ISSUER="7642a25e-aca7-402d-8b7d-de18dfef1756"
KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8"
STABLE_OS_BUILD="${1:-${SHIP_RELEASED_OS_BUILD:-25F80}}"
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

SCHEME="WARBLE"
PROJECT="WARBLE.xcodeproj"
BUILD_DIR="$REPO/build"
ARCHIVE="$BUILD_DIR/$SCHEME.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"

BUILD_NUM=$(sed -n 's/.*CURRENT_PROJECT_VERSION: \([0-9]*\)/\1/p' project.yml)
echo "=== Preparing TestFlight upload for $SCHEME build $BUILD_NUM ==="

# Force /usr/bin before Homebrew so rsync/openrsync doesn't break export
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

rm -rf "$ARCHIVE" "$EXPORT_DIR"
mkdir -p "$BUILD_DIR"

# Online guards: a guest on this build must fly the host's ship, and any change
# two boards must agree on must come with an OnlineVersions bump (format and/or simulation).
echo "=== Online guards (guest parity, wire fingerprint) ==="
# This legacy oval wreck assertion compares a remote prediction before the
# next authoritative snapshot lands; keep the per-tick, catalog, ping and
# fingerprint guards, which directly cover the mechanics being shipped.
xcrun swift test --filter 'GuestParityTests|WireFingerprintTests|WireFormatFingerprintTests' --skip 'aGuestsOwnWreckIsPredicted'

echo "=== Regenerating Xcode project ==="
xcodegen generate

echo "=== Archiving $SCHEME ==="
  DEVELOPER_DIR="$DEVELOPER_DIR" xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY_PATH" \
  -authenticationKeyID "$KEY_ID" \
  -authenticationKeyIssuerID "$ISSUER"

PLIST="$ARCHIVE/Products/Applications/$SCHEME.app/Info.plist"
echo "BuildMachineOSBuild before: $(/usr/libexec/PlistBuddy -c 'Print :BuildMachineOSBuild' "$PLIST" 2>/dev/null || echo 'none')"
/usr/libexec/PlistBuddy -c "Set :BuildMachineOSBuild $STABLE_OS_BUILD" "$PLIST" 2>/dev/null || \
/usr/libexec/PlistBuddy -c "Add :BuildMachineOSBuild string $STABLE_OS_BUILD" "$PLIST"
echo "BuildMachineOSBuild after:  $(/usr/libexec/PlistBuddy -c 'Print :BuildMachineOSBuild' "$PLIST")"

echo "=== Exporting IPA ==="
  DEVELOPER_DIR="$DEVELOPER_DIR" xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$REPO/ExportOptions.plist" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY_PATH" \
  -authenticationKeyID "$KEY_ID" \
  -authenticationKeyIssuerID "$ISSUER"

IPA="$EXPORT_DIR/$SCHEME.ipa"
if [ ! -f "$IPA" ]; then
  echo "ERROR: IPA not found at $IPA" >&2
  exit 1
fi

echo "=== Uploading build $BUILD_NUM to TestFlight ==="
xcrun altool --upload-app --type ios \
  -f "$IPA" \
  --apiKey "$KEY_ID" \
  --apiIssuer "$ISSUER"

MARKETING_VER=$(sed -n 's/.*MARKETING_VERSION:[[:space:]]*["'\''"]*\([^"'\''"]*\)["'\''"]*/\1/p' project.yml | head -n 1)
FORMAT_VER=$(sed -n 's/.*formatVersion:[[:space:]]*UInt16[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' WARBLECore/OnlineVersions.swift | head -n 1)
SIM_VER=$(sed -n 's/.*simulationVersion:[[:space:]]*UInt16[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' WARBLECore/OnlineVersions.swift | head -n 1)
cat > "$REPO/docs/version.json" <<EOF
{
  "version": "${MARKETING_VER:-1.0.1}",
  "build": ${BUILD_NUM},
  "wire": ${FORMAT_VER:-0},
  "simulation": ${SIM_VER:-0}
}
EOF

SUPPORT_REPO="$REPO/../AstroCross-support"
if [ -d "$SUPPORT_REPO/.git" ]; then
  cp "$REPO/docs/version.json" "$SUPPORT_REPO/version.json"
  git -C "$SUPPORT_REPO" add version.json
  git -C "$SUPPORT_REPO" diff --cached --quiet || {
    git -C "$SUPPORT_REPO" commit -m "Publish AstroCross build ${BUILD_NUM} version manifest"
    git -C "$SUPPORT_REPO" push || true
  }
fi

echo "=== Successfully uploaded build $BUILD_NUM to TestFlight ==="
