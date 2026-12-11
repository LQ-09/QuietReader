#!/bin/sh
set -eu
cd "$(dirname "$0")"
STAGE=$(mktemp -d /private/tmp/quietreader-build.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT INT TERM
APP="$STAGE/QuietReader.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" .build-cache build
xcrun swiftc -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/QuietReader" \
  -module-cache-path "$PWD/.build-cache" -target arm64-apple-macosx14.0 \
  -framework AppKit -framework SwiftUI -framework PDFKit -framework WebKit -framework Security -framework CryptoKit -framework AVFoundation -framework CoreImage
cp -RX Resources/. "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.quietreader.app</string>
<key>CFBundleName</key><string>QuietReader</string>
<key>CFBundleExecutable</key><string>QuietReader</string>
<key>CFBundleVersion</key><string>11</string>
<key>CFBundleShortVersionString</key><string>1.5.3</string>
<key>CFBundleIconFile</key><string>QuietReader.icns</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>PDF document</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array></dict></array>
</dict></plist>
PLIST
xattr -r -d com.apple.FinderInfo "$APP" 2>/dev/null || true
xattr -r -d com.apple.ResourceFork "$APP" 2>/dev/null || true
SIGNING_DIR="$HOME/Library/Application Support/LockIn/Signing"
if [ "${QUIETREADER_AD_HOC_SIGNING:-0}" != 1 ] && [ -f "$SIGNING_DIR/identity.txt" ]; then
  if [ -f "$SIGNING_DIR/keychain-password" ]; then
    security unlock-keychain -p "$(cat "$SIGNING_DIR/keychain-password")" "$SIGNING_DIR/signing.keychain-db"
  fi
  codesign --force --sign "$(cat "$SIGNING_DIR/identity.txt")" --keychain "$SIGNING_DIR/signing.keychain-db" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"
COPYFILE_DISABLE=1 ditto --norsrc --noextattr "$APP" "$PWD/build/QuietReader.app"
COPYFILE_DISABLE=1 ditto -c -k --norsrc --noextattr --keepParent "$APP" "$PWD/build/QuietReader.zip"
echo "Built: $PWD/build/QuietReader.app"
