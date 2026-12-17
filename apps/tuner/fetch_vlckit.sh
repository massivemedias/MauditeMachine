#!/bin/bash
# Télécharge le dernier VLCKit 3.x macOS depuis VideoLAN dans ./vendor
set -euo pipefail
cd "$(dirname "$0")"
BASE=https://download.videolan.org/pub/cocoapods/prod
NAME=$(curl -fsSL "$BASE/" | grep -oE '[">]VLCKit-3\.[0-9.]+-[0-9a-f]+-[0-9a-f]+\.tar\.xz' | sed 's/^.//' | sort -V | tail -1)
echo "VLCKit : $NAME"
mkdir -p vendor/tmp
curl -fsSL "$BASE/$NAME" -o vendor/vlckit.tar.xz
tar -xJf vendor/vlckit.tar.xz -C vendor/tmp
XC=$(find vendor/tmp -type d -name 'VLCKit.xcframework' | head -1 || true)
if [ -n "$XC" ]; then
  FW=$(find "$XC" -maxdepth 2 -type d -name VLCKit.framework | grep -i macos | head -1 || true)
else
  FW=$(find vendor/tmp -type d -name VLCKit.framework | head -1 || true)
fi
[ -n "$FW" ] || { echo "VLCKit.framework introuvable dans l'archive"; find vendor/tmp -maxdepth 3; exit 1; }
echo "Framework : $FW"
rm -rf vendor/VLCKit.framework; ditto "$FW" vendor/VLCKit.framework
rm -rf vendor/tmp vendor/vlckit.tar.xz
