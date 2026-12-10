#!/bin/bash
# Builds build/Organizer.app (release). Use --install to copy it into /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Organizer.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Organizer "$APP/Contents/MacOS/Organizer"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ ! -f build/AppIcon.icns ]; then
  ICONSET=build/AppIcon.iconset
  mkdir -p "$ICONSET"
  swift scripts/make-icon.swift build/icon_1024.png
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Signature : avec une identité stable (certificat de développement du trousseau), macOS garde les autorisations
# (micro, enregistrement de l'écran et de l'audio, agenda…) d'un build à l'autre. Une signature ad hoc change à
# chaque build et les fait redemander. L'identité choisie est mémorisée dans build/.sign-identity (non suivi par git) ;
# ORGANIZER_SIGN_IDENTITY permet d'en imposer une, « - » force la signature ad hoc.
IDENTITY="${ORGANIZER_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && [ -f build/.sign-identity ]; then IDENTITY="$(cat build/.sign-identity)"; fi
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/^ *1\)/ {print $2}')"
fi
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ] && codesign --force --deep --sign "$IDENTITY" "$APP" >/dev/null 2>&1; then
  echo "$IDENTITY" > build/.sign-identity
  echo "✓ signé avec l'identité du trousseau (autorisations conservées entre les builds)"
else
  codesign --force --deep --sign - "$APP" >/dev/null
  echo "⚠ signature ad hoc : macOS redemandera les autorisations après chaque build"
fi
echo "✓ $APP"

if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/Organizer.app
  cp -R "$APP" /Applications/
  echo "✓ installé dans /Applications"
fi
