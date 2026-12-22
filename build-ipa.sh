#!/usr/bin/env bash
set -euo pipefail

# Build a signed Portal.ipa for iOS with an Apple Development team.
# Usage: PORTAL_DEVELOPMENT_TEAM=XXXXXXXXXX ./build-ipa.sh
# Default team: 3Z586KMX37 (Dylan Soria Personal Team).

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

NAME="Portal"
SCHEME="Portal"
TEAM="${PORTAL_DEVELOPMENT_TEAM:-3Z586KMX37}"
BUNDLE_SUFFIX="${PORTAL_BUNDLE_SUFFIX:-}"
DERIVED="$TMPDIR/$NAME/iphoneos"

echo "==> Fetching SSL certificates"
rm -rf deps
mkdir -p deps
curl -fsSL "https://backloop.dev/pack.json" -o cert.json
jq -r '.cert' cert.json > deps/server.crt
jq -r '.key1, .key2' cert.json > deps/server.pem
jq -r '.info.domains.commonName' cert.json > deps/commonName.txt

echo "==> Building $NAME ($SCHEME, Release, team $TEAM)"
rm -rf _build "$DERIVED"
xcodebuild \
  -project Portal.xcodeproj \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED" \
  -skipPackagePluginValidation \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  PORTAL_DISAMBIGUATOR="$BUNDLE_SUFFIX" \
  build

APP_SRC="_build/Applications/$NAME.app"
if [ ! -d "$APP_SRC" ]; then
  echo "error: built app not found at $APP_SRC" >&2
  exit 1
fi

echo "==> Assembling payload"
rm -rf _build/Payload
mkdir -p _build/Payload
cp -R "$APP_SRC" "_build/Payload/$NAME.app"
APP="_build/Payload/$NAME.app"

if [ ! -f "$APP/embedded.mobileprovision" ]; then
  echo "error: built app has no embedded provisioning profile" >&2
  exit 1
fi

# Keep the signing identity and entitlements that Xcode used.
SIGN_IDENTITY_NAME="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [ -z "$SIGN_IDENTITY_NAME" ]; then
  echo "error: could not read the signing identity" >&2
  exit 1
fi
# Several certificates can share one name, so use the SHA-1 hash of the
# leaf certificate that Xcode signed the app with.
CERT_DIR="$(mktemp -d)"
codesign -d --extract-certificates="$CERT_DIR/cert" "$APP" 2>/dev/null || true
SIGN_IDENTITY="$(shasum -a 1 "$CERT_DIR/cert0" 2>/dev/null | awk '{print toupper($1)}')"
rm -rf "$CERT_DIR"
if [ -z "$SIGN_IDENTITY" ]; then
  echo "error: could not resolve the signing identity hash" >&2
  exit 1
fi
ENT_PLIST="$(mktemp)"
codesign -d --entitlements :- "$APP" > "$ENT_PLIST" 2>/dev/null

# Copy certificates before signing so they are sealed by the signature.
cp deps/* "$APP/"
find "$APP" -type d -exec chmod 0755 {} +
chmod 0755 "$APP/$NAME"

echo "==> Signing app with: $SIGN_IDENTITY_NAME ($SIGN_IDENTITY)"
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ENT_PLIST" --timestamp=none "$APP"
rm -f "$ENT_PLIST"

echo "==> Verifying signature"
codesign --verify --deep --strict "$APP"

echo "==> Packaging IPA"
mkdir -p packages
rm -f "packages/$NAME.ipa"
ditto -c -k --sequesterRsrc --keepParent _build/Payload "packages/$NAME.ipa"

echo "==> Done: packages/$NAME.ipa ($(stat -f%z "packages/$NAME.ipa") bytes)"
