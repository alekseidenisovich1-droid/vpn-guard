#!/bin/sh
# Сборка VPN Guard.app (нужны только Command Line Tools).
set -eu
cd "$(dirname "$0")"
APP="build/VPN Guard.app"
TMP=$(mktemp -d)
swift make_icon.swift "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o AppIcon.icns
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" main.swift Island.swift Settings.swift \
  -o "$APP/Contents/MacOS/VPNGuard" -framework Cocoa -framework Network -framework SwiftUI -framework ServiceManagement
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.vpnguard</string>
<key>CFBundleName</key><string>VPN Guard</string>
<key>CFBundleExecutable</key><string>VPNGuard</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>3.0</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PL
cp AppIcon.icns "$APP/Contents/Resources/"
rm -rf "$TMP"
codesign --force -s - "$APP"
touch "$APP"
echo "OK: $APP"
