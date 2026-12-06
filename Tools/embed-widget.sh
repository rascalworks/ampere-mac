#!/bin/bash
# Copies the 1×1 Ampere Player widget into the SwiftPM app bundle.
# Xcode embeds it itself; this hook covers build-macos-app.sh, which assembles
# the app with SwiftPM and would otherwise ship without the extension.
# Runs before signing, with APP_BUNDLE set. See release.conf BUILD_HOOK.
set -eu

[ -n "${APP_BUNDLE:-}" ] || { echo "embed-widget: APP_BUNDLE is not set" >&2; exit 1; }

case "${CONFIGURATION:-release}" in
    debug|Debug) configuration="Debug" ;;
    *) configuration="Release" ;;
esac

case "${ARCHITECTURE:-host}" in
    universal) archs="arm64 x86_64" ;;
    x86_64) archs="x86_64" ;;
    arm64) archs="arm64" ;;
    *) archs="$(uname -m)" ;;
esac

root="$(cd "$(dirname "$0")/.." && pwd)"
symroot="$root/.build/widget-extension"
rm -rf "$symroot"

echo "==> Building AmpereWidget ($configuration, $archs)"
xcodebuild \
    -project "$root/Ampere.xcodeproj" \
    -target AmpereWidget \
    -configuration "$configuration" \
    -destination "generic/platform=macOS" \
    SYMROOT="$symroot" \
    ARCHS="$archs" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_STYLE=Manual \
    build

appex="$(find "$symroot" -type d -name AmpereWidget.appex | head -n 1)"
[ -n "$appex" ] || { echo "embed-widget: AmpereWidget.appex not found under $symroot" >&2; exit 1; }

mkdir -p "$APP_BUNDLE/Contents/PlugIns"
rm -rf "$APP_BUNDLE/Contents/PlugIns/AmpereWidget.appex"
cp -R "$appex" "$APP_BUNDLE/Contents/PlugIns/AmpereWidget.appex"
echo "==> Embedded $APP_BUNDLE/Contents/PlugIns/AmpereWidget.appex"
