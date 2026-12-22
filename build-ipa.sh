#!/usr/bin/env bash
set -euo pipefail

# Build an unsigned Portal.ipa for iOS.
# Just run: ./build-ipa.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

NAME="Portal"
SCHEME="Portal"
DERIVED="$TMPDIR/$NAME/iphoneos"
IPA="packages/$NAME.ipa"

for tool in xcodebuild jq curl ditto; do
  if ! command -v "$tool" > /dev/null 2>&1; then
    echo "error: '$tool' is missing. Install Xcode and run this script again." >&2
    exit 1
  fi
done

echo "==> Downloading server certificates"
rm -rf deps
mkdir -p deps
curl -fsSL "https://backloop.dev/pack.json" -o cert.json
jq -r '.cert' cert.json > deps/server.crt
jq -r '.key1, .key2' cert.json > deps/server.pem
jq -r '.info.domains.commonName' cert.json > deps/commonName.txt

echo "==> Building Portal (unsigned)"
rm -rf _build "$DERIVED"
xcodebuild \
  -project Portal.xcodeproj \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED" \
  -skipPackagePluginValidation \
  -quiet \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
  build

APP_SRC="_build/Applications/$NAME.app"
if [ ! -d "$APP_SRC" ]; then
  echo "error: could not find the built app at $APP_SRC" >&2
  exit 1
fi

echo "==> Packaging Portal.ipa"
rm -rf _build/Payload
mkdir -p _build/Payload
cp -R "$APP_SRC" "_build/Payload/$NAME.app"
APP="_build/Payload/$NAME.app"

# Make sure no signature is left in the bundle.
rm -rf "$APP/_CodeSignature"
rm -f "$APP/embedded.mobileprovision"

# Put the server certificates inside the app before zipping.
cp deps/* "$APP/"
find "$APP" -type d -exec chmod 0755 {} +
chmod 0755 "$APP/$NAME"

mkdir -p packages
rm -f "$IPA"
ditto -c -k --sequesterRsrc --keepParent _build/Payload "$IPA"

echo
echo "Done! Unsigned IPA: $ROOT/$IPA"
echo "Size: $(du -h "$IPA" | cut -f1)"
open -R "$IPA" 2>/dev/null || true
