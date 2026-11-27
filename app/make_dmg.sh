#!/bin/sh
# Builds build/Bookworm-<version>.dmg: the app with its engine inside, and a shortcut to /Applications.
# It is not notarised, so a Mac that downloads it asks before it opens the app.
set -eu
cd "$(dirname "$0")"
./build.sh --bundle
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
dmg="build/Bookworm-$version.dmg"
rm -f "$dmg"
ln -sfn /Applications build/bundle/Applications
hdiutil create -quiet -srcfolder build/bundle -format ULFO -volname Bookworm "$dmg"
echo "built $PWD/$dmg ($(du -h "$dmg" | cut -f1))"
