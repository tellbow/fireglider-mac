#!/usr/bin/env bash
# Builds the fireglider CLI and FireGlider.app from the shared fg driver. Needs: brew install libusb
set -euo pipefail
cd "$(dirname "$0")"
USB_CFLAGS=$(pkg-config --cflags libusb-1.0)
# Static libusb, so the app runs on Macs without Homebrew.
USB_LIBS="$(pkg-config --variable=libdir libusb-1.0)/libusb-1.0.a -lobjc -framework IOKit -framework CoreFoundation -framework Security"
mkdir -p build
# Build for the oldest macOS the app supports, not the one doing the build.
MIN_MACOS=14.0
export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS

clang -O2 -Wall -Wextra $USB_CFLAGS -c fg.c -o build/fg.o
clang -O2 -Wall -Wextra flash.c flash_test.c -o build/flash_test_c && ./build/flash_test_c
clang -O2 -Wall -Wextra build/fg.o flash.c fireglider.c $USB_LIBS -o fireglider

APP=FireGlider.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -Onone FlashProgram.swift flash_test.swift -o build/flash_test && ./build/flash_test
mkdir -p "$APP/Contents/Resources"
swiftc -O -target "$(uname -m)-apple-macos$MIN_MACOS" -parse-as-library -import-objc-header fg.h FireGlider.swift FlashProgram.swift build/fg.o $USB_LIBS \
  -o "$APP/Contents/MacOS/FireGlider"
cp AppIcon.icns "$APP/Contents/Resources/"
# The factory button program of this mouse, for "Load Factory Program".
[ -f backup/script-1d00-original.bin ] && cp backup/script-1d00-original.bin "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>FireGlider</string>
  <key>CFBundleIdentifier</key><string>local.fireglider</string>
  <key>CFBundleName</key><string>FireGlider</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION:-0.1}</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
# A stable identity keeps the Accessibility permission across rebuilds; ad-hoc changes it every build.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "built ./fireglider and ./$APP"
