#!/bin/sh
# Builds build/Glowworm.app. The app runs the engine from this checkout, so do not move the checkout.
set -eu
cd "$(dirname "$0")"
engine="$(cd ../engine && pwd)"
uv sync --project "$engine"
swift build -c release
app=build/Glowworm.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/Glowworm "$app/Contents/MacOS/Glowworm"
cp Info.plist "$app/Contents/Info.plist"
plutil -insert GlowwormEngineDirectory -string "$engine" "$app/Contents/Info.plist"
# A real identity keeps the Accessibility grant across rebuilds; an ad-hoc one loses it each time.
identity="$(security find-identity -v -p codesigning | awk 'NR == 1 && $1 == "1)" { print $2 }')"
codesign --force --sign "${identity:--}" "$app"
echo "built $PWD/$app"
