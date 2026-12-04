#!/bin/sh
# Build "dist/Key Condom.app": the first-run window plus the command-line tool.
set -e
cd "$(dirname "$0")"
# one binary for Apple silicon and Intel
swiftc -O claw.swift -target arm64-apple-macos12.0 -o claw.arm64
swiftc -O claw.swift -target x86_64-apple-macos12.0 -o claw.x86_64
lipo -create claw.arm64 claw.x86_64 -output claw && rm claw.arm64 claw.x86_64
APP="dist/Key Condom.app"; R="$APP/Contents/Resources"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$R/skills/key-condom"
cp claw "$APP/Contents/MacOS/KeyCondom"
cp claw keycondom.py publik.py app.html "$R/"
cp skills/key-condom/SKILL.md "$R/skills/key-condom/"
[ -f publik-app-token.txt ] && cp publik-app-token.txt "$R/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Key Condom</string>
<key>CFBundleDisplayName</key><string>Key Condom</string>
<key>CFBundleIdentifier</key><string>com.publik.keycondom</string>
<key>CFBundleExecutable</key><string>KeyCondom</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
