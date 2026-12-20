#!/bin/sh
# Builds MacKnows.app in this folder (ad-hoc signed).
set -e
swift build -c release
APP=MacKnows.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS"
cp .build/release/MacKnows "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MacKnows</string>
  <key>CFBundleIdentifier</key><string>com.sethhorsley.macknows</string>
  <key>CFBundleExecutable</key><string>MacKnows</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP. Add it in System Settings > Privacy & Security > Full Disk Access, then open it."
