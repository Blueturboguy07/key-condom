#!/bin/sh
# Release a version: ./release.sh 0.1.3
# Runs on the Mac that holds the Sparkle private key (~/.keycondom-release/sparkle_private_key). The key never goes to GitHub.
set -e
cd "$(dirname "$0")"
V="$1"; [ -n "$V" ] || { echo "usage: ./release.sh VERSION"; exit 1; }
KEY="$HOME/.keycondom-release/sparkle_private_key"; [ -f "$KEY" ] || { echo "no Sparkle private key at $KEY"; exit 1; }
[ -x .sparkle/bin/sign_update ] || { echo "run ./build-app.sh once: it downloads Sparkle"; exit 1; }
BUILD=$(echo "$V" | awk -F. '{print $1*10000+$2*100+$3}')
echo "$V" > VERSION
sed -i '' "s/^APP_VERSION = \".*\"/APP_VERSION = \"$V\"/" publik.py
sed -i '' "s/\"version\": \".*\"/\"version\": \"$V\"/" .claude-plugin/plugin.json
git add -A
git diff --cached --quiet || git commit -q -m "$V"
git push -q
SHA=$(git rev-parse HEAD)
echo "Waiting for the tests of $SHA ..."
sleep 20
for W in mac.yml windows.yml; do
  ID=$(gh run list --workflow $W --commit "$SHA" -L 1 --json databaseId -q '.[0].databaseId')
  [ -n "$ID" ] || ID=$(gh workflow run $W >/dev/null && sleep 15 && gh run list --workflow $W --commit "$SHA" -L 1 --json databaseId -q '.[0].databaseId')
  gh run watch "$ID" --exit-status >/dev/null || { echo "$W failed: run $ID. No release."; exit 1; }
  eval "RUN_$(echo $W | cut -d. -f1)=$ID"
done
T=$(mktemp -d)
gh run download "$RUN_mac" -n mac -D "$T/mac" >/dev/null
gh run download "$RUN_windows" -n key-condom-windows -D "$T/win" >/dev/null
MAC="$T/mac/dist/key-condom-mac.zip"; DMG="$T/mac/dist/KeyCondom.dmg"
WIN="$T/win/key-condom-windows.zip"; EXE="$T/win/KeyCondomSetup.exe"
mv "$T/win/key-condom-setup.exe" "$EXE"
SIG=$(.sparkle/bin/sign_update -f "$KEY" "$MAC")       # sparkle:edSignature="..." length="..."
cat > appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Key Condom</title>
    <item>
      <title>$V</title>
      <pubDate>$(date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$V</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/Blueturboguy07/key-condom/releases/download/v$V/key-condom-mac.zip" type="application/octet-stream" $SIG />
    </item>
  </channel>
</rss>
XML
# publik serves appcast.xml of the published release to the app (publikhq.com/api/updates/key-condom/appcast.xml).
# The copy in the repository is the feed of versions 0.1.2 to 0.1.4.
# the .dmg and the .exe are the downloads for people; the Mac zip is what Sparkle installs
gh release create "v$V" "$DMG" "$EXE" "$MAC" "$WIN" appcast.xml --target "$SHA" --title "Key Condom $V" --notes "${2:-Key Condom $V}"
git add appcast.xml && git commit -q -m "Update feed: $V" && git push -q
rm -rf "$T"
echo "Released $V. The update feed points to it."
