#!/bin/bash
# LCUpdateChecker 本地构建（未签名 dylib）
set -e
cd "$(dirname "$0")"
SDK="${IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo /private/tmp/ios-sdks/iPhoneOS16.5.sdk)}"
clang -Os -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
  -dynamiclib -fobjc-arc \
  -framework UIKit -framework Foundation -framework Security -framework QuartzCore -framework CoreGraphics -framework UserNotifications -framework BackgroundTasks -framework ImageIO -framework AVFoundation -framework CoreMedia -framework UniformTypeIdentifiers -lcompression -lz \
  -install_name @rpath/LCUpdateChecker.dylib \
  -o LCUpdateChecker.dylib LCUpdateChecker.m
strip -x LCUpdateChecker.dylib
codesign -f -s - LCUpdateChecker.dylib
file LCUpdateChecker.dylib
echo "OK: LCUpdateChecker.dylib"
