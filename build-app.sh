#!/bin/sh
# Builds a universal MacKnows.app and MacKnows-<version>.zip in this folder.
#   SIGN_ID="Developer ID Application: ..."  sign for distribution (default: ad-hoc)
#   NOTARY_PROFILE=name                      also notarize and staple (xcrun notarytool store-credentials name)
set -e
VERSION=${VERSION:-0.1.0}
ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS
BIN=$(swift build -c release $ARCHS --show-bin-path)/MacKnows
APP=MacKnows.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ICONSET=$(mktemp -d)/AppIcon.iconset
swift scripts/make-icon.swift assets/AppIcon-source.heic "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN" "$APP/Contents/MacOS/"
# swift build bakes in rpaths to this machine's toolchains; XProtect blocks binaries with them.
otool -l "$APP/Contents/MacOS/MacKnows" | awk '/LC_RPATH/{r=1} r&&/ path /{print $2; r=0}' | sort -u | grep -v '^/usr/lib/swift$' |
  while read -r p; do install_name_tool -delete_rpath "$p" "$APP/Contents/MacOS/MacKnows"; done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MacKnows</string>
  <key>CFBundleIdentifier</key><string>com.sethhorsley.macknows</string>
  <key>CFBundleExecutable</key><string>MacKnows</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
ZIP="MacKnows-$VERSION.zip"
if [ -n "$SIGN_ID" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
else
  codesign --force --sign - "$APP"
fi
ditto -c -k --keepParent "$APP" "$ZIP"
if [ -n "$NOTARY_PROFILE" ]; then
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  ditto -c -k --keepParent "$APP" "$ZIP"   # re-zip with the stapled ticket
fi
shasum -a 256 "$ZIP"
echo "Add $APP in System Settings > Privacy & Security > Full Disk Access, then open it."
