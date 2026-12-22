#!/bin/bash
# Construit Tuner.app (universel si possible). Usage : ./build.sh [dossier_VLCKit]
set -euo pipefail
cd "$(dirname "$0")"
VLC_DIR="${1:-vendor}"
FW="$VLC_DIR/VLCKit.framework"
[ -d "$FW" ] || { echo "VLCKit.framework introuvable dans $VLC_DIR (lance fetch_vlckit.sh)"; exit 1; }

OUT=build; APP="$OUT/Tuner.app"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"

ARCHS_FW=$(lipo -archs "$FW/VLCKit" 2>/dev/null || echo arm64)
echo "VLCKit archs: $ARCHS_FW"
BINS=()
for A in arm64 x86_64; do
  case " $ARCHS_FW " in *" $A "*) ;; *) continue;; esac
  swiftc -O -parse-as-library -target "$A-apple-macos13.0" \
    -import-objc-header Sources/Bridging.h -F "$VLC_DIR" -framework VLCKit \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/*.swift -o "$OUT/Tuner-$A"
  BINS+=("$OUT/Tuner-$A")
done
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/Tuner"

ditto "$FW" "$APP/Contents/Frameworks/VLCKit.framework"
# moteur d'isolation IA (demucs/build_demucs.sh)
if [ -x "$VLC_DIR/demucs-bin/tuner-demucs" ]; then cp "$VLC_DIR/demucs-bin/tuner-demucs" "$APP/Contents/MacOS/"; else echo "tuner-demucs absent : isolation sans IA seulement"; fi
sed "s/BUILD_NUMBER/${BUILD_NUMBER:-1}/" Resources/Info.plist > "$APP/Contents/Info.plist"

ICONSET="$OUT/AppIcon.iconset"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

ditto Resources/decks "$APP/Contents/Resources/decks"
ditto Resources/mm "$APP/Contents/Resources/mm"
cp Resources/mm-logo.png Resources/mm-mark.png Resources/k1.png Resources/alu-dark.jpg Resources/fa-solid-900.ttf Resources/fa-brands-400.ttf Resources/RobotRadicals.ttf Resources/PlusJakartaSans-ExtraBold.ttf Resources/PlusJakartaSans-Bold.ttf Resources/PlusJakartaSans-SemiBold.ttf Resources/PlusJakartaSans-Medium.ttf Resources/PlusJakartaSans-OFL.txt Resources/BarlowSemiCondensed-SemiBold.ttf Resources/BarlowSemiCondensed-Medium.ttf Resources/BarlowSemiCondensed-OFL.txt Resources/FontAwesome-LICENSE.txt Resources/mm-releases.json "$APP/Contents/Resources/"

codesign --force --deep --sign - "$APP"
echo "OK : $APP"
