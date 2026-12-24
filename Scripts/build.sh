#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/release
stage="$(mktemp -d "$PWD/build/release/.assemble.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Better Cut.app"
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
mkdir -p build/BetterCut.iconset "$app/Contents/MacOS" "$app/Contents/Resources" outputs
swift Scripts/Artwork.swift build
iconutil -c icns build/BetterCut.iconset -o "$app/Contents/Resources/BetterCut.icns"
cp build/BetterCut.iconset/icon_128x128.png "$app/Contents/Resources/Logo.png"
cp build/Sample.png "$app/Contents/Resources/"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$app/Contents/"
for cpu in arm64 x86_64; do
    swiftc -swift-version 5 -target "$cpu-apple-macos14.0" -O -whole-module-optimization Sources/*.swift -o "build/BetterCut-$cpu"
done
lipo -create build/BetterCut-arm64 build/BetterCut-x86_64 -output "$app/Contents/MacOS/BetterCut"
codesign --force --sign "${CODE_SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
lipo -archs "$app/Contents/MacOS/BetterCut"
ditto -c -k --sequesterRsrc --keepParent "$app" "outputs/Better-Cut-$version-universal.zip"
unzip -tq "outputs/Better-Cut-$version-universal.zip"
# Publish only the contents assembled in this build.
destination="build/release/Better Cut.app"
if [[ -e "$destination" ]]; then
    [[ ! -L "$destination" && "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" == "studio.harbor.bettercut" ]]
    mv "$destination" "$stage/previous"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$destination"; fi
    exit 1
fi
