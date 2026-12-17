#!/bin/bash
# Installe ou met à jour Tuner dans /Applications
set -euo pipefail
URL="https://github.com/massivemedias/MauditeMachine/releases/download/tuner-latest/Tuner.zip"
TMP=$(mktemp -d)
echo "Téléchargement de Tuner..."
curl -fsSL "$URL" -o "$TMP/Tuner.zip"
osascript -e 'quit app "Tuner"' 2>/dev/null || true
ditto -x -k "$TMP/Tuner.zip" "$TMP"
rm -rf /Applications/Tuner.app
mv "$TMP/Tuner.app" /Applications/
xattr -dr com.apple.quarantine /Applications/Tuner.app 2>/dev/null || true
rm -rf "$TMP"
echo "Tuner installé dans Applications."
open /Applications/Tuner.app
