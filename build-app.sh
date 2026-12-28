#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release -j 4
APP="${1:-build/FLOW.app}"
[ ! -e "$APP" ] || { echo "Choose a new output path for FLOW.app" >&2; exit 1; }
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TrafficFloat "$APP/Contents/MacOS/TrafficFloat"
mkdir -p "$APP/Contents/Resources/memory"
cp scripts/memory/memory_watch.py scripts/memory/flow_export.py scripts/memory/setup_flow.py "$APP/Contents/Resources/memory/"
if [ -f "Resources/AppIcon.icns" ]; then
  cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>FLOW</string>
<key>CFBundleDisplayName</key><string>FLOW</string>
<key>CFBundleIdentifier</key><string>local.trafficfloat</string>
<key>CFBundleExecutable</key><string>TrafficFloat</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1.1</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/strip -S "$APP/Contents/MacOS/TrafficFloat"
codesign --force --sign - --identifier local.trafficfloat "$APP" >/dev/null
codesign --verify --strict "$APP"
echo "$APP"
