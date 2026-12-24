#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release
APP="${1:-build/TrafficFloat.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TrafficFloat "$APP/Contents/MacOS/TrafficFloat"
if [ -f "Resources/AppIcon.icns" ]; then
  cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>TrafficFloat</string>
<key>CFBundleDisplayName</key><string>TrafficFloat</string>
<key>CFBundleIdentifier</key><string>local.trafficfloat</string>
<key>CFBundleExecutable</key><string>TrafficFloat</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - --identifier local.trafficfloat "$APP" >/dev/null
codesign --verify --strict "$APP"
echo "$APP"
