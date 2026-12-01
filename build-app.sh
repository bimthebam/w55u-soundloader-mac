#!/bin/zsh
# Builds "Sound Loader.app" into ./dist
set -euo pipefail
cd "${0:A:h}"

# Universal binary (Apple Silicon + Intel)
BUILD=(swift build -c release --arch arm64 --arch x86_64)
"${BUILD[@]}"
BIN="$("${BUILD[@]}" --show-bin-path)/SoundLoader"
APP="dist/Sound Loader.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SoundLoader"
cp -R Localization/*.lproj "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Sound Loader</string>
  <key>CFBundleDisplayName</key><string>Sound Loader</string>
  <key>CFBundleIdentifier</key><string>local.soundloader.mac</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>de</string></array>
  <key>CFBundleExecutable</key><string>SoundLoader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
ditto -c -k --keepParent "$APP" "dist/SoundLoader-$VERSION-macOS.zip"
echo "Built: $APP and dist/SoundLoader-$VERSION-macOS.zip"
