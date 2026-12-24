#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/BetterCut.iconset
swift Scripts/Artwork.swift build
cp build/BetterCut.iconset/icon_128x128.png build/Logo.png
opts=(-swift-version 5 -target "$(uname -m)-apple-macos14.0")
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/Entry.swift ]]; then sources+=("$file"); fi
done
swiftc "${opts[@]}" "${sources[@]}" Tests/StudioTests.swift -o build/studio-tests
build/studio-tests
swiftc "${opts[@]}" Sources/Editor*.swift Tests/EditorTests.swift -o build/editor-tests
build/editor-tests
swiftc "${opts[@]}" Sources/PinnedCut.swift Tests/PinnedCutTests.swift -o build/pin-tests
build/pin-tests
swiftc "${opts[@]}" Sources/{DisplayControl,DisplayModel,DisplayBackend}.swift Tests/DisplayTests.swift -o build/display-tests
build/display-tests
swiftc "${opts[@]}" Sources/{RecordingEngine,RecordingFiles,RecordingSelection,RecordingSession,Preferences,Media,HotKeys}.swift Tests/RecordingTests.swift -o build/recording-tests
build/recording-tests
