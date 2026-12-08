#!/bin/bash
# Builds Chicken.app on this Mac and packages dist/Chicken.dmg (open it, drag Chicken into Applications).
# ARCHS="arm64" bash build.sh        Apple silicon only (faster, for testing)
# SWIFT_FLAGS="-D CHICKEN_TEST"      adds the dev-only test hooks (never use for a release)
# NO_DMG=1                           skip the disk image
# APP=/Applications/Chicken.app      build straight into the installed app, updating it in place (dev.command does this)
set -euo pipefail
cd "$(dirname "$0")"
APP="${APP:-build/Chicken.app}"
ARCHS="${ARCHS:-arm64 x86_64}"
rm -rf build dist
mkdir -p build dist
for arch in $ARCHS; do
  xcrun swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" ${SWIFT_FLAGS:-} Sources/*.swift -o "build/Chicken-$arch"
done
# test the bare binary, outside any app bundle, so macOS never sees a second Chicken.app
"build/Chicken-${ARCHS%% *}" --selftest
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create build/Chicken-* -output "$APP/Contents/MacOS/Chicken"
cp Info.plist "$APP/Contents/Info.plist"
cp Sounds/*.wav "$APP/Contents/Resources/"
iconutil -c icns Icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
# a real signing identity keeps macOS permissions across updates; ad-hoc works but loses them each build
ID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "signed with: ${ID:-ad-hoc}"

if [ "${NO_DMG:-}" != "1" ]; then
  if python3 -c "import dmgbuild" 2>/dev/null || python3 -m pip install --user --quiet dmgbuild 2>/dev/null; then
    python3 -m dmgbuild -s dmg/settings.py -D app="$APP" Chicken dist/Chicken.dmg
  else
    # plain image without the background if dmgbuild can't be installed
    mkdir -p build/dmg && cp -R "$APP" build/dmg/ && ln -s /Applications build/dmg/Applications
    hdiutil create -volname Chicken -srcfolder build/dmg -ov -format UDZO dist/Chicken.dmg
  fi
  [ -n "$ID" ] && codesign --force --sign "$ID" dist/Chicken.dmg
fi
echo "BUILD OK"
