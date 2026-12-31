#!/bin/bash
# Notarizes and staples build/Use That Screen.app, which bundle.sh must have signed with a
# Developer ID certificate. The upload uses the Apple account signed in to Xcode, so no notary
# password or API key is needed; xcodebuild only accepts an archive, hence the wrapper below.
set -euo pipefail
cd "$(dirname "$0")/.."

APP='build/Use That Screen.app'
INFO="$APP/Contents/Info.plist"
TEAM="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || { echo "$APP is not signed with a Developer ID" >&2; exit 1; }
ID="$(plutil -extract CFBundleIdentifier raw "$INFO")"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO")"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ARCHIVE="$WORK/app.xcarchive"
mkdir -p "$ARCHIVE/Products/Applications"
ditto "$APP" "$ARCHIVE/Products/Applications/$(basename "$APP")"

cat > "$ARCHIVE/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>ArchiveVersion</key><integer>2</integer>
    <key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
    <key>Name</key><string>Use That Screen</string>
    <key>SchemeName</key><string>usethatscreen</string>
    <key>ApplicationProperties</key>
    <dict>
        <key>ApplicationPath</key><string>Applications/$(basename "$APP")</string>
        <key>Architectures</key><array><string>arm64</string><string>x86_64</string></array>
        <key>CFBundleIdentifier</key><string>${ID}</string>
        <key>CFBundleShortVersionString</key><string>${VERSION}</string>
        <key>CFBundleVersion</key><string>${VERSION}</string>
        <key>SigningIdentity</key><string>Developer ID Application</string>
        <key>Team</key><string>${TEAM}</string>
    </dict>
</dict>
</plist>
EOF
cat > "$WORK/options.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>destination</key><string>upload</string>
    <key>teamID</key><string>${TEAM}</string>
    <key>signingStyle</key><string>manual</string>
    <key>signingCertificate</key><string>Developer ID Application</string>
</dict>
</plist>
EOF

xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$WORK/options.plist" \
    -exportPath "$WORK/upload" > "$WORK/upload.log" 2>&1 || { cat "$WORK/upload.log" >&2; exit 1; }

DEADLINE=$((SECONDS + 1800))
until xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$WORK/notarized" \
    > "$WORK/notary.log" 2>&1; do
    # Any other failure is a rejection or an account problem, which waiting does not fix.
    if ((SECONDS > DEADLINE)) || ! grep -q 'is processing' "$WORK/notary.log"; then cat "$WORK/notary.log" >&2; exit 1; fi
    sleep 10
done

rm -rf "$APP"
ditto "$WORK/notarized/$(basename "$APP")" "$APP"
xcrun stapler validate -q "$APP"
spctl --assess --type execute "$APP"
echo "notarized $APP"
