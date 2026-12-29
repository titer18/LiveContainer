#!/bin/bash
# Build the two LiveContainer Add-On dylibs:
#   dist/LCRemoteAddOn.dylib  -> host side (HTTP API, 8848): Documents/Tweaks/UIAddOns/
#   dist/LCRemoteGuest.dylib  -> guest side (sidecar, 8850 + stdout/stderr redirect): Documents/Tweaks/global/
#
# Requirements: full Xcode with the iPhoneOS SDK (xcodebuild / xcrun / swiftc).
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT_DIR"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
BUILD="$PROJECT_DIR/build"
DIST="$PROJECT_DIR/dist"
mkdir -p "$BUILD" "$DIST"

echo "== [1/5] Host Swift sources -> object"
xcrun --sdk iphoneos swiftc \
  -target arm64-apple-ios15.0 -sdk "$SDK_PATH" \
  -module-name LCRemoteAddOn -O -whole-module-optimization -parse-as-library \
  -import-objc-header "$PROJECT_DIR/Host/LCRemoteAddOn-Bridging.h" \
  -emit-objc-header-path "$BUILD/LCRemoteAddOn-Swift.h" \
  -emit-object -o "$BUILD/LCRemoteAddOn.o" \
  "$PROJECT_DIR"/Host/Sources/*.swift

echo "== [2/5] Host ObjC entry (constructor) + sign-support -> objects"
xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -isysroot "$SDK_PATH" \
  -fobjc-arc -fmodules -O2 -I "$BUILD" \
  -c "$PROJECT_DIR/Host/LCRemoteAddOnMain.m" -o "$BUILD/LCRemoteAddOnMain.o"
xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -isysroot "$SDK_PATH" \
  -fobjc-arc -fmodules -O2 -I "$BUILD" \
  -c "$PROJECT_DIR/Host/LCRemoteSignSupport.m" -o "$BUILD/LCRemoteSignSupport.o"

echo "== [3/5] Link host dylib"
xcrun --sdk iphoneos swiftc -target arm64-apple-ios15.0 -sdk "$SDK_PATH" -emit-library \
  -o "$BUILD/LCRemoteAddOn.dylib" \
  "$BUILD/LCRemoteAddOn.o" "$BUILD/LCRemoteAddOnMain.o" "$BUILD/LCRemoteSignSupport.o" \
  -framework Foundation -framework UIKit -framework SwiftUI -framework Network \
  -framework AVFoundation -framework Security -framework CryptoKit \
  -Xlinker -undefined -Xlinker dynamic_lookup \
  -Xlinker -install_name -Xlinker @rpath/LCRemoteAddOn.dylib

echo "== [4/5] Guest dylib (ObjC sidecar + constructor)"
xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -isysroot "$SDK_PATH" \
  -dynamiclib -fobjc-arc -fblocks -O2 \
  -framework Foundation -framework UIKit -framework Vision -framework CoreGraphics \
  -Wl,-undefined,dynamic_lookup \
  -install_name @rpath/LCRemoteGuest.dylib \
  "$PROJECT_DIR/Guest/LCGuestSidecar.m" "$PROJECT_DIR/Guest/LCRemoteGuestMain.m" \
  -o "$BUILD/LCRemoteGuest.dylib"

echo "== [5/5] Ad-hoc sign + verify"
codesign --force --sign - --timestamp=none "$BUILD/LCRemoteAddOn.dylib"
codesign --force --sign - --timestamp=none "$BUILD/LCRemoteGuest.dylib"
codesign --verify --strict "$BUILD/LCRemoteAddOn.dylib"
codesign --verify --strict "$BUILD/LCRemoteGuest.dylib"
cp "$BUILD/LCRemoteAddOn.dylib" "$DIST/LCRemoteAddOn.dylib"
cp "$BUILD/LCRemoteGuest.dylib" "$DIST/LCRemoteGuest.dylib"
file "$DIST/LCRemoteAddOn.dylib" "$DIST/LCRemoteGuest.dylib"
shasum -a 256 "$DIST/LCRemoteAddOn.dylib" "$DIST/LCRemoteGuest.dylib"
echo "BUILD OK"
