#!/usr/bin/env bash
set -euo pipefail

# Build an unsigned/ad-hoc signed Portal.ipa for iOS.
# Usage: ./build-ipa.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

NAME="Portal"
SCHEME="Portal"
DERIVED="$TMPDIR/$NAME/iphoneos"
ENTITLEMENTS="Portal/Supporting Files/Portal.entitlements"

echo "==> Fetching SSL certificates"
rm -rf deps
mkdir -p deps
curl -fsSL "https://backloop.dev/pack.json" -o cert.json
jq -r '.cert' cert.json > deps/server.crt
jq -r '.key1, .key2' cert.json > deps/server.pem
jq -r '.info.domains.commonName' cert.json > deps/commonName.txt

echo "==> Building $NAME ($SCHEME, Release)"
rm -rf _build "$DERIVED"
xcodebuild \
  -project Portal.xcodeproj \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED" \
  -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO \
  ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
  build

APP_SRC="_build/Applications/$NAME.app"
if [ ! -d "$APP_SRC" ]; then
  echo "error: built app not found at $APP_SRC" >&2
  exit 1
fi

echo "==> Assembling payload"
mkdir -p _build/Payload
cp -R "$APP_SRC" "_build/Payload/$NAME.app"
APP="_build/Payload/$NAME.app"

# Copy certificates before signing so they are sealed by the signature.
cp deps/* "$APP/"
find "$APP" -type d -exec chmod 0755 {} +
chmod 0755 "$APP/$NAME"

echo "==> Signing nested code"
sign_code() {
  codesign --force --sign - --timestamp=none "$@"
}

# Sign frameworks and dynamic libraries first.
while IFS= read -r -d '' item; do
  sign_code "$item"
done < <(find "$APP/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0 2>/dev/null || true)

# Sign app extensions.
while IFS= read -r -d '' appex; do
  sign_code "$appex"
done < <(find "$APP/PlugIns" -maxdepth 1 -name '*.appex' -print0 2>/dev/null || true)

# Sign the app itself last.
sign_code --entitlements "$ENTITLEMENTS" "$APP"

echo "==> Verifying signature"
codesign --verify --deep --strict "$APP"

echo "==> Packaging IPA"
mkdir -p packages
rm -f "packages/$NAME.ipa"
ditto -c -k --sequesterRsrc --keepParent _build/Payload "packages/$NAME.ipa"

echo "==> Done: packages/$NAME.ipa ($(stat -f%z "packages/$NAME.ipa") bytes)"
