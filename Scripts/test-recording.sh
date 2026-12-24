#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/Entry.swift ]]; then sources+=("$file"); fi
done
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${sources[@]}" \
    Tests/WindowRecordingTests.swift -o build/test-window-recording
build/test-window-recording
