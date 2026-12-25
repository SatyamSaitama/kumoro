#!/bin/zsh
# Packages build/Kumoro.app into a DMG installer that installs itself when opened at build/Kumoro.dmg.
# Optional environment variables for distribution builds:
#   CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE="your-keychain-notarytool-profile"
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" != "--skip-build" ]]; then
  ./scripts/build_app.sh release
fi

APP="build/Kumoro.app"
DMG="build/Kumoro.dmg"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/kumoro-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

if [[ ! -d "$APP" ]]; then
  echo "Missing $APP — run ./scripts/build_app.sh release first." >&2
  exit 1
fi

cp -R "$APP" "$STAGE/Kumoro.app"
# Only the app: opening it installs it (KumoroSelfInstall), so there is nothing to drag.

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  echo "Signing $STAGE/Kumoro.app with $CODESIGN_IDENTITY..."
  codesign --force --deep --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$STAGE/Kumoro.app"
fi

rm -f "$DMG"
hdiutil create -volname "Install Kumoro" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "Submitting $DMG for notarization using profile $NOTARY_PROFILE..."
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
else
  echo "Note: Created local ad-hoc DMG (not notarized). Set CODESIGN_IDENTITY and NOTARY_PROFILE for public distribution."
fi

echo "Built $DMG"
