#!/bin/sh
set -eu
cd "$(dirname "$0")"
TEST_DIR=$(mktemp -d /private/tmp/quietreader-appendix.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT INT TERM
APP="$TEST_DIR/Check.app"
mkdir -p .build-cache "$APP/Contents/MacOS" "$APP/Contents/Resources"
COPYFILE_DISABLE=1 ditto --norsrc --noextattr Resources "$APP/Contents/Resources"
printf '%s' '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.quietreader.tests</string><key>CFBundleExecutable</key><string>Check</string></dict></plist>' > "$APP/Contents/Info.plist"
xcrun swiftc -parse-as-library Sources/API.swift Sources/Appendix.swift Sources/Reader.swift Sources/Conversation.swift Sources/Codex.swift Sources/DeskCamera.swift Tests/AppendixCheck.swift \
  -o "$APP/Contents/MacOS/Check" -module-cache-path "$PWD/.build-cache" \
  -framework AppKit -framework SwiftUI -framework WebKit -framework PDFKit -framework Security -framework CryptoKit -framework AVFoundation -framework CoreImage
"$APP/Contents/MacOS/Check"
