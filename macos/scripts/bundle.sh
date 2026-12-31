#!/bin/bash
# Builds build/Use That Screen.app (menu bar app) from the Swift package.
# SIGN_IDENTITY="Developer ID Application" signs it for notarization; without it the app is
# ad-hoc signed. Screen Recording and Accessibility permissions attach to the app's signature; an
# ad-hoc signature changes on every build, so macOS may ask again after rebuilding.
# NATIVE_TOUCH=1 builds the experimental app of docs/NATIVE-TOUCH.md instead, under its own name.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME='Use That Screen'
ID=com.usethatscreen.host
MIN_MACOS=14.0
BUILD=(swift build -c release --arch arm64 --arch x86_64)
if [ "${NATIVE_TOUCH:-}" = 1 ]; then
    ./NativeTouch/fetch.sh
    NAME='Use That Screen Native Touch'
    ID=com.usethatscreen.host.experimental
    MIN_MACOS=26.0
    BUILD=(swift build -c release --arch arm64 --scratch-path .build-native-touch)
fi

"${BUILD[@]}"
BIN="$("${BUILD[@]}" --show-bin-path)/usethatscreen"
APP="build/$NAME.app"
VERSION="${USETHATSCREEN_VERSION:-0.2.3}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/usethatscreen"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [ "${NATIVE_TOUCH:-}" = 1 ]; then
    for b in "$(dirname "$BIN")"/*.bundle; do ditto "$b" "$APP/Contents/Resources/$(basename "$b")"; done
    ditto NativeTouch/deps/licenses "$APP/Contents/Resources/licenses"
    cp .build-native-touch/checkouts/BigInt/LICENSE.md "$APP/Contents/Resources/licenses/LICENSE-BigInt.md"
fi
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>${ID}</string>
    <key>CFBundleName</key><string>${NAME}</string>
    <key>CFBundleDisplayName</key><string>${NAME}</string>
    <key>CFBundleExecutable</key><string>usethatscreen</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
    <key>NSLocalNetworkUsageDescription</key><string>Use That Screen finds and connects to devices on your local network.</string>
    <key>NSBonjourServices</key><array><string>_usethatscreen._tcp</string></array>
</dict>
</plist>
EOF
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$APP"
else
    codesign --force --sign - --timestamp=none "$APP"
fi
echo "built $APP"
