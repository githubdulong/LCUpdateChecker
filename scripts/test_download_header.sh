#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
echo "Header screenshots in $work"
if [[ $# -gt 0 ]]; then
    sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
    target=("-target" "$(uname -m)-apple-ios15.0-simulator")
else
    sdk="$(xcrun --sdk macosx --show-sdk-path)"
    target=("-target" "$(uname -m)-apple-ios15.0-macabi" "-F$sdk/System/iOSSupport/System/Library/Frameworks" "-L$sdk/System/iOSSupport/usr/lib")
fi
{ sed 's/^__attribute__((constructor)) static void LCUCInit/static void LCUCInit/' LCUpdateChecker.m; echo; cat tests/test_download_header.m; } |
    xcrun clang "${target[@]}" -isysroot "$sdk" -fobjc-arc -I. \
        -framework UIKit -framework Foundation -framework Security -framework QuartzCore -framework CoreGraphics \
        -framework UserNotifications -framework BackgroundTasks -framework ImageIO -framework AVFoundation -framework CoreMedia \
        -framework UniformTypeIdentifiers -lcompression -x objective-c - -o "$work/HeaderTest"
if [[ $# -gt 0 ]]; then
    xcrun simctl spawn "$1" "$work/HeaderTest" "$work"
else
    "$work/HeaderTest" "$work"
fi
