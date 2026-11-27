#!/bin/sh
# Builds build/Bookworm.app. The app runs the engine from this checkout, so do not move the checkout.
# With --bundle it builds build/bundle/Bookworm.app instead, with the engine and Python inside.
set -eu
cd "$(dirname "$0")"
engine="$(cd ../engine && pwd)"
bundle="${1:-}"
app=build/Bookworm.app
if [ "$bundle" = --bundle ]; then app=build/bundle/Bookworm.app; else uv sync --project "$engine"; fi
swift build -c release
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Bookworm "$app/Contents/MacOS/Bookworm"
cp Info.plist "$app/Contents/Info.plist"
# An .icon and not a plain .icns: macOS 27 shrinks an .icns onto a grey tile at 16 and 32 px.
# Absolute paths: actool can resolve a relative one against the folder of an earlier run.
xcrun actool "$PWD/AppIcon.icon" --compile "$PWD/$app/Contents/Resources" --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 15.0 --output-partial-info-plist "$PWD/.build/icon.plist" --errors --warnings
if [ "$bundle" = --bundle ]; then
    ./bundle_engine.sh "$app/Contents/Resources/engine"
else
    plutil -insert BookwormEngineDirectory -string "$engine" "$app/Contents/Info.plist"
fi
# A real identity keeps the Accessibility grant across rebuilds; an ad-hoc one loses it each time.
identity="$(security find-identity -v -p codesigning | awk 'NR == 1 && $1 == "1)" { print $2 }')"
codesign --force --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "built $PWD/$app"
