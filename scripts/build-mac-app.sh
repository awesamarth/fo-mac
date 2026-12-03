#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration=${1:-debug}
case "$configuration" in debug|release) ;; *) echo "Usage: $0 [debug|release]" >&2; exit 2 ;; esac

swift build --configuration "$configuration"
bin_dir=$(swift build --configuration "$configuration" --show-bin-path)
mkdir -p build
stage=$(mktemp -d "build/.bundle.XXXXXX")
trap 'rm -rf "$stage"' EXIT

app="$stage/Fo.app"
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin_dir/FoMac" "$app/Contents/MacOS/FoMac"
install -m 644 src/Info.plist "$app/Contents/Info.plist"
# App icon: the tile is Fo's face (Android's launcher face on a soft white fill), as an Icon Composer document.
# actool compiles it to Assets.car (macOS 26 reads this, so the icon isn't boxed in a grey tile) and AppIcon.icns.
mkdir -p "$app/Contents/Resources"
icon_out=$(mktemp -d)
xcrun actool src/Resources/AppIcon.icon --compile "$icon_out" --platform macosx --minimum-deployment-target 15.0 \
  --app-icon AppIcon --include-all-app-icons --target-device mac --output-partial-info-plist "$icon_out/partial.plist" >/dev/null
install -m 644 "$icon_out/Assets.car" "$app/Contents/Resources/Assets.car"
install -m 644 "$icon_out/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
rm -rf "$icon_out"
# Inter (SIL OFL, licence alongside) is registered from Resources/Fonts via ATSApplicationFontsPath.
mkdir -p "$app/Contents/Resources/Fonts"
install -m 644 src/Resources/Fonts/* "$app/Contents/Resources/Fonts/"
install -m 644 src/Resources/fo-avatar.png "$app/Contents/Resources/fo-avatar.png"
install -m 644 src/Resources/fo-menubar.png "src/Resources/fo-menubar@2x.png" "$app/Contents/Resources/"
# Fo web's notification chime (two sine tones), used as the notification sound.
install -m 644 src/Resources/fo-chime.wav "$app/Contents/Resources/fo-chime.wav"
install -m 644 src/Resources/Doodles/*.png "$app/Contents/Resources/"
# LiveKit (voice) ships WebRTC and its core as dynamic frameworks, plus a SwiftPM resource bundle.
mkdir -p "$app/Contents/Frameworks"
for framework in "$bin_dir"/*.framework; do
    [ -e "$framework" ] && ditto "$framework" "$app/Contents/Frameworks/$(basename "$framework")"
done
for bundle in "$bin_dir"/*.bundle; do
    [ -e "$bundle" ] && ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
# A stable local identity keeps the Keychain designated requirement the same across rebuilds.
# Without it (another Mac), fall back to ad-hoc signing; Keychain will then ask after each rebuild.
identity="${FO_SIGNING_IDENTITY:-Fo Local Signing}"
if security find-identity -p codesigning | grep -q "\"$identity\""; then signer="$identity"; else signer="-"; fi
# Sign nested code first; the app's seal then covers it.
for framework in "$app"/Contents/Frameworks/*.framework; do
    [ -e "$framework" ] && codesign --force --sign "$signer" "$framework"
done
codesign --force --sign "$signer" "$app"
codesign --verify --strict "$app"
rm -rf "build/Fo.app" "build/Fo Mac.app"
mv "$app" "build/Fo.app"
printf 'Built %s/build/Fo.app\n' "$PWD"
