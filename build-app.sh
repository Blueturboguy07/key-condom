#!/bin/sh
# Build "dist/Key Condom.app": the first-run window (with Sparkle updates) plus the command-line tool.
set -e
cd "$(dirname "$0")"
V=$(cat VERSION)
BUILD=$(echo "$V" | awk -F. '{print $1*10000+$2*100+$3}')
SP=.sparkle
if [ ! -d "$SP/Sparkle.framework" ]; then      # the official Sparkle release, checked against its checksum
  mkdir -p "$SP"
  curl -sL -o "$SP/Sparkle.tar.xz" https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
  echo "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27  $SP/Sparkle.tar.xz" | shasum -a 256 -c
  tar -xf "$SP/Sparkle.tar.xz" -C "$SP"
fi
# the tool: one binary for Apple silicon and Intel, no Sparkle in it
for A in arm64 x86_64; do
  swiftc -O claw.swift PublikReport.swift -target $A-apple-macos12.0 -o claw.$A
  swiftc -O claw.swift PublikReport.swift -D SPARKLE -F "$SP" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -target $A-apple-macos12.0 -o app.$A
done
lipo -create claw.arm64 claw.x86_64 -output claw
lipo -create app.arm64 app.x86_64 -output app.bin
rm claw.arm64 claw.x86_64 app.arm64 app.x86_64
APP="dist/Key Condom.app"; R="$APP/Contents/Resources"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$R/skills/key-condom"
mv app.bin "$APP/Contents/MacOS/KeyCondom"
ditto "$SP/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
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
<key>CFBundleShortVersionString</key><string>$V</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>SUFeedURL</key><string>https://publikhq.com/api/updates/key-condom/appcast.xml</string>
<key>SUPublicEDKey</key><string>jkcyuKtwoMXnfeDrTVOpjPm+sJ/rOycdaiTSSrSOhRc=</string>
<key>SUEnableAutomaticChecks</key><true/>
<key>SUAutomaticallyUpdate</key><true/>
<key>SUScheduledCheckInterval</key><integer>86400</integer>
</dict></plist>
PLIST
if [ -n "$SIGN_ID" ]; then
  # Developer ID with the hardened runtime, inside first: Apple notarizes only this
  S="codesign --force --options runtime --timestamp --sign"
  F="$APP/Contents/Frameworks/Sparkle.framework"
  $S "$SIGN_ID" "$F/Versions/B/XPCServices/Installer.xpc"
  $S "$SIGN_ID" --preserve-metadata=entitlements "$F/Versions/B/XPCServices/Downloader.xpc"
  $S "$SIGN_ID" "$F/Versions/B/Autoupdate"
  $S "$SIGN_ID" "$F/Versions/B/Updater.app"
  $S "$SIGN_ID" "$F"
  $S "$SIGN_ID" claw                       # the copy next to keycondom.py
  $S "$SIGN_ID" "$R/claw"
  $S "$SIGN_ID" "$APP"
  codesign --verify --deep --strict "$APP"
else
  codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true
fi
echo "Built $APP $V ($BUILD)"
