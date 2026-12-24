#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
    Sources/{RecordingEngine,RecordingSelection}.swift Tests/SelectionTests.swift -o build/test-selection
build/test-selection
