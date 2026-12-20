#!/bin/sh
# Builds a universal, ad-hoc signed MacKnows.app and MacKnows-<version>.zip in this folder.
set -e
VERSION=${VERSION:-0.1.0}
ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS
BIN=$(swift build -c release $ARCHS --show-bin-path)/MacKnows
APP=MacKnows.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MacKnows</string>
  <key>CFBundleIdentifier</key><string>com.sethhorsley.macknows</string>
  <key>CFBundleExecutable</key><string>MacKnows</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
ditto -c -k --keepParent "$APP" "MacKnows-$VERSION.zip"
shasum -a 256 "MacKnows-$VERSION.zip"
echo "Add $APP in System Settings > Privacy & Security > Full Disk Access, then open it."
