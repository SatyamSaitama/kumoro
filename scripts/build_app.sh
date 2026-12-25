#!/bin/zsh
# Builds "Kumoro.app" into ./build and signs it (with the local "Kumoro Dev" certificate when present).
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
swift build -c "$CONFIG"
if [[ ${2:-} == --candidate ]]; then
  # One fixed folder, replaced each time: macOS ties its screen-capture approval to the app's
  # location, so a new random folder per build made it ask again after every rebuild.
  APP="build/candidate.dev/Kumoro.app"
  pkill -TERM -f "$PWD/$APP/Contents/MacOS/" 2>/dev/null && sleep 2 || true
  rm -rf "$APP"
  mkdir -p build/candidate.dev
else
  APP="build/Kumoro.app"
  rm -rf "$APP"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIG/Kumoro" "$APP/Contents/MacOS/Kumoro"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ ! -f build/AppIcon.icns || scripts/make_icon.swift -nt build/AppIcon.icns ]]; then
  ICONSET=build/AppIcon.iconset
  mkdir -p "$ICONSET"
  swift scripts/make_icon.swift build/icon_1024.png
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/voice_server.py "$APP/Contents/Resources/voice_server.py"
cp Resources/parakeet.py "$APP/Contents/Resources/parakeet.py"
cp Resources/parakeet-requirements.txt "$APP/Contents/Resources/parakeet-requirements.txt"
cp Resources/kokoro_server.py "$APP/Contents/Resources/kokoro_server.py"
# Open-licensed notes assets (handwriting fonts, SVG icons and illustrations; see assets/notes/manifest.json).
if [ -d assets/notes ]; then
  rm -rf "$APP/Contents/Resources/notes-assets"
  mkdir -p "$APP/Contents/Resources/notes-assets"
  cp -R assets/notes/manifest.json assets/notes/library assets/notes/fonts assets/notes/licenses "$APP/Contents/Resources/notes-assets/"
fi
# Kumoro's excalidraw-sketch skill: its drawing rules and SVG → native Excalidraw converter, for Kumoro's whiteboard drawing.
if [ -d skills/excalidraw-sketch ]; then
  mkdir -p "$APP/Contents/Resources/excalidraw-sketch/scripts"
  cp skills/excalidraw-sketch/SKILL.md "$APP/Contents/Resources/excalidraw-sketch/SKILL.md"
  cp skills/excalidraw-sketch/scripts/svg_to_excalidraw.py "$APP/Contents/Resources/excalidraw-sketch/scripts/svg_to_excalidraw.py"
fi
# Sign with the local "Kumoro Dev" certificate when this Mac has one: every build then carries the
# same identity (bundle id + that certificate), so macOS privacy grants such as Screen Recording are
# given once instead of after each rebuild. Without it, fall back to an ad-hoc signature.
DEV_ID=$(security find-identity -p codesigning 2>/dev/null | awk '/"Kumoro Dev"/ { print $2; exit }')
if [[ -n "$DEV_ID" ]]; then
  codesign --force --sign "$DEV_ID" --identifier dev.kumoro.app "$APP"
else
  codesign --force --sign - --identifier dev.kumoro.app \
    -r='designated => identifier "dev.kumoro.app"' "$APP"
fi
echo "Built $APP"
