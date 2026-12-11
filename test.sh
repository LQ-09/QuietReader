#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build .build-cache
xcrun swiftc -parse-as-library Sources/API.swift Tests/Checks.swift -o build/checks \
 -module-cache-path "$PWD/.build-cache" -framework AppKit -framework PDFKit -framework Security
PORT_FILE=$(mktemp)
python3 Tests/mock_server.py "$PORT_FILE" &
MOCK_PID=$!
trap 'kill "$MOCK_PID" 2>/dev/null || true; rm -f "$PORT_FILE"' EXIT INT TERM
for attempt in 1 2 3 4 5; do [ -s "$PORT_FILE" ] && break; sleep 0.2; done
if [ ! -s "$PORT_FILE" ]; then echo "Local mock server could not start." >&2; exit 1; fi
build/checks "$(cat "$PORT_FILE")"
