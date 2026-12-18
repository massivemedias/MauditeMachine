#!/bin/bash
# Installe ou met à jour Tuner dans /Applications
set -euo pipefail
URL="https://github.com/massivemedias/MauditeMachine/releases/download/tuner-latest/Tuner.zip"
TMP=$(mktemp -d)
echo "Téléchargement de Tuner..."
curl -fL --progress-bar --connect-timeout 20 --retry 2 "$URL" -o "$TMP/Tuner.zip"
echo "Fermeture de Tuner..."
# demande polie, puis on force si Tuner ne répond pas en 5 s
( osascript -e 'quit app "Tuner"' >/dev/null 2>&1 & p=$!; sleep 5; kill $p 2>/dev/null ) || true
pkill -x Tuner 2>/dev/null || true
sleep 1
echo "Installation..."
ditto -x -k "$TMP/Tuner.zip" "$TMP"
rm -rf /Applications/Tuner.app
mv "$TMP/Tuner.app" /Applications/
xattr -dr com.apple.quarantine /Applications/Tuner.app 2>/dev/null || true
rm -rf "$TMP"
echo "Tuner installé dans Applications."
open /Applications/Tuner.app
