#!/bin/bash
# Paste Excalidraw clipboard JSON into an Excalidraw window on macOS, like a person pressing ⌘V,
# then put your clipboard text back.
#
#   paste_macos.sh clip.json [App] [x,y]
#
#   clip.json  output of: svg_to_excalidraw.py drawing.svg -o clip.json
#   App        the app showing Excalidraw (default: "Google Chrome"; also Safari, Arc, "Brave Browser", Excalidraw…)
#   x,y        optional screen point (top-left origin) to click first. Excalidraw takes a paste only when its
#              canvas has focus, and centers the paste on the pointer, so this also picks where it lands.
#
# Needs Accessibility permission for the app running this script (System Settings › Privacy & Security ›
# Accessibility), because it sends a click and ⌘V.
set -euo pipefail

clip="${1:?usage: paste_macos.sh clip.json [App] [x,y]}"
app="${2:-Google Chrome}"
point="${3:-}"

saved="$(pbpaste 2>/dev/null || true)"
restore() { printf '%s' "$saved" | pbcopy; }
trap restore EXIT

pbcopy < "$clip"
osascript -e "tell application \"$app\" to activate"
sleep 0.25

if [[ -n "$point" ]]; then
  x="${point%,*}"; y="${point#*,}"
  osascript -l JavaScript - "$x" "$y" <<'JXA'
ObjC.import('CoreGraphics');
function run(argv) {
  const p = $.CGPointMake(Number(argv[0]), Number(argv[1]));
  for (const t of [$.kCGEventMouseMoved, $.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) {
    const e = $.CGEventCreateMouseEvent(null, t, p, $.kCGMouseButtonLeft);
    $.CGEventPost($.kCGHIDEventTap, e);
    delay(0.05);
  }
}
JXA
  sleep 0.1
fi

osascript -e 'tell application "System Events" to keystroke "v" using command down'
sleep 0.5   # let the page read the clipboard before it's put back
echo "pasted $(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["elements"]))' "$clip") elements into $app"
