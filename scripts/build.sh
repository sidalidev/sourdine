#!/bin/bash
# Builds Sourdine.app (universal, release), with its microphone driver inside, into build/.
# Usage: scripts/build.sh            (version from the VERSION file)
#
# Signed with the Developer ID in $SOURDINE_IDENTITY, or the first one in the Keychain. The driver only
# obeys an app signed by its own team: to build your own copy, set SOURDINE_TEAM to your team and sign
# with your own identity. Without an identity the app is signed ad hoc: it watches and cuts, but the
# driver can't be installed.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(tr -d '[:space:]' < VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
IDENTITY="${SOURDINE_IDENTITY-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -n 1)}"
TEAM_FLAG=()
[ -n "${SOURDINE_TEAM:-}" ] && TEAM_FLAG=(-Xcc "-DSOURDINE_CONTROLLER_TEAM=\"$SOURDINE_TEAM\"")
OUT="build"
APP="$OUT/Sourdine.app"
DRIVER="$APP/Contents/Resources/Sourdine.driver"

echo "Building Sourdine $VERSION ($BUILD_NUMBER)"
swift build -c release --arch arm64 --arch x86_64 ${TEAM_FLAG[@]+"${TEAM_FLAG[@]}"} >/dev/null
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
BIN="$BIN_DIR/Sourdine"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents" "$DRIVER/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Sourdine"
# The keeper: starts Sourdine with your session and again if something stops it (a launch agent).
cp "$BIN_DIR/SourdineKeeper" "$APP/Contents/MacOS/SourdineKeeper"
cp packaging/dev.sidali.sourdine.keeper.plist "$APP/Contents/Library/LaunchAgents/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" packaging/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp packaging/alert.wav "$APP/Contents/Resources/alert.wav"

# The driver: the same C sources the tests run, as a Core Audio plug-in.
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" packaging/Driver-Info.plist > "$DRIVER/Contents/Info.plist"
clang -bundle -std=gnu11 -O2 -Wall -Wextra -Wno-unused-parameter -arch arm64 -arch x86_64 -mmacosx-version-min=14.4 \
  -fvisibility=hidden -DSOURDINE_DRIVER_BUNDLE ${SOURDINE_TEAM:+-DSOURDINE_CONTROLLER_TEAM="\"$SOURDINE_TEAM\""} \
  -ISources/SourdineAudio/include -ISources/SourdineDriver/include \
  Sources/SourdineDriver/sourdine_driver.c Sources/SourdineAudio/sourdine_audio.c \
  -framework CoreAudio -framework CoreFoundation -Wl,-exported_symbol,_SourdineDriverCreate \
  -o "$DRIVER/Contents/MacOS/Sourdine"

# Icon: SVG to every size iconutil wants.
RSVG="$(command -v rsvg-convert || echo /opt/homebrew/bin/rsvg-convert)"
ICONSET="$OUT/Sourdine.iconset"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  "$RSVG" -w "$size" -h "$size" packaging/icon.svg -o "$ICONSET/icon_${size}x${size}.png"
  "$RSVG" -w $((size * 2)) -h $((size * 2)) packaging/icon.svg -o "$ICONSET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Sourdine.icns"
rm -rf "$ICONSET"

if [ -n "$IDENTITY" ]; then
  sign() { codesign --force --options runtime --timestamp -s "$IDENTITY" "$@"; }
else
  echo "No Developer ID in the Keychain: signed ad hoc, the microphone can't be installed"
  sign() { codesign --force -s - "$@"; }
fi
sign "$DRIVER"
sign --identifier dev.sidali.sourdine.keeper "$APP/Contents/MacOS/SourdineKeeper"
sign --entitlements packaging/Sourdine.entitlements "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Sourdine"))"
