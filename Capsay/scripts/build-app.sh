#!/bin/zsh
# Builds build/Capsay.app.   SIGN_IDENTITY="My Cert" scripts/build-app.sh  to sign with a certificate.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="build/Capsay.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/Capsay" "$APP/Contents/MacOS/"
# Every app build gets the next build number (the version itself, like 2.0, is set by hand).
BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist) + 1 ))
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" Resources/Info.plist
cp Resources/Info.plist "$APP/Contents/"
ditto "$BIN/llama.framework" "$APP/Contents/Frameworks/llama.framework"
for bundle in "$BIN"/*.bundle(N); do ditto "$bundle" "$APP/Contents/Resources/${bundle:t}"; done

# Use the local certificate if scripts/make-signing-cert.sh has been run; otherwise ad-hoc.
IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  security find-identity -p codesigning | grep -q "Capsay Local Signing" && IDENTITY="Capsay Local Signing" || IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/llama.framework"
codesign --force --sign "$IDENTITY" --entitlements Resources/Capsay.entitlements "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
