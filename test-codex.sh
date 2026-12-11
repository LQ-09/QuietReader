#!/bin/sh
# Local check of the Codex CLI bridge with fake `codex` scripts: no real Codex call, no network, no credentials.
set -eu
cd "$(dirname "$0")"
TEST_DIR=$(mktemp -d /private/tmp/quietreader-codex.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT INT TERM
APP="$TEST_DIR/CodexCheck.app"
mkdir -p .build-cache "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R Resources/. "$APP/Contents/Resources"
printf '%s' '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.quietreader.codex-test</string><key>CFBundleExecutable</key><string>CodexCheck</string></dict></plist>' > "$APP/Contents/Info.plist"
xcrun swiftc -parse-as-library Sources/API.swift Sources/Appendix.swift Sources/Reader.swift Sources/Conversation.swift Sources/Codex.swift Sources/DeskCamera.swift Tests/CodexCheck.swift \
  -o "$APP/Contents/MacOS/CodexCheck" -module-cache-path "$PWD/.build-cache" \
  -framework AppKit -framework SwiftUI -framework WebKit -framework PDFKit -framework Security -framework CryptoKit -framework AVFoundation -framework CoreImage
"$APP/Contents/MacOS/CodexCheck"
