#!/bin/zsh
# Builds a universal (Apple Silicon + Intel) MechKeys.app into build/.
#   VERSION=1.2.0 macos/build.sh        set the app version (default: 1.0.0)
#   macos/build.sh --install            also copy the app into ~/Applications
#   SIGN_IDENTITY="Developer ID Application: ..." macos/build.sh   sign with a real identity (default: ad-hoc)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
VERSION="${VERSION#v}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP=build/MechKeys.app

rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for arch in arm64 x86_64; do
  # miniaudio decoder (C) for exact per-key slicing; Swift calls it through decode.h.
  clang -Os -w -ffunction-sections -fdata-sections -target "$arch-apple-macos13" -c macos/decode.c -o "build/obj/decode-$arch.o"
  swiftc -O -swift-version 5 -target "$arch-apple-macos13" -import-objc-header macos/decode.h \
    macos/main.swift "build/obj/decode-$arch.o" -Xlinker -dead_strip -o "build/obj/MechKeys-$arch"
  strip -x "build/obj/MechKeys-$arch"
done
lipo -create build/obj/MechKeys-arm64 build/obj/MechKeys-x86_64 -output "$APP/Contents/MacOS/MechKeys"
rm -rf build/obj

cp -R Sounds "$APP/Contents/Resources/Sounds"
cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MechKeys</string>
  <key>CFBundleDisplayName</key><string>MechKeys</string>
  <key>CFBundleIdentifier</key><string>io.github.ravindrakele.mechkeys</string>
  <key>CFBundleExecutable</key><string>MechKeys</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
echo "Built $APP (version $VERSION, $(lipo -archs "$APP/Contents/MacOS/MechKeys"))"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  [[ -d ~/Applications/MechKeys.app ]] && rm -rf ~/Applications/MechKeys.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/MechKeys.app"
fi
