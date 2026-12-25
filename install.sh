#!/bin/zsh
# Builds Kumoro on this Mac and puts it in Applications. Run it again to update.
set -euo pipefail
stop() { echo "$1" >&2; exit 1 }
[[ "$(uname -m)" == arm64 ]] || stop "Kumoro needs an Apple silicon Mac."
(( $(sw_vers -productVersion | cut -d. -f1) >= 14 )) || stop "Kumoro needs macOS 14 or later."
ready() { xcode-select -p && xcrun --find swift && xcrun --show-sdk-path } >/dev/null 2>&1
if ! xcode-select -p >/dev/null 2>&1; then
  echo "First, Kumoro needs Apple's free tools (about 2 GB). Click Install in the window that just opened."
  echo "Keep this window open. It carries on by itself when they're ready. (Closed the other one? Press Control C and paste the line again.)"
  xcode-select --install >/dev/null 2>&1 || true
  until ready; do sleep 5; done
fi

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
echo "Downloading Kumoro…"
git clone --quiet --depth 1 "${KUMORO_SOURCE:-https://github.com/SatyamSaitama/kumoro.git}" "$work/kumoro"
echo "Building it. This takes a few minutes…"
(cd "$work/kumoro" && ./scripts/build_app.sh release >"$work/build.log" 2>&1) || { grep -E "error:" "$work/build.log" | sort -u >&2; tail -5 "$work/build.log" >&2; stop "The build failed." }

apps=${KUMORO_APPS:-/Applications}
if [[ -d "$apps/Kumoro.app" ]]; then
  pkill -TERM -f "$apps/Kumoro.app/Contents/MacOS/" 2>/dev/null && sleep 2 || true
  mkdir -p "$HOME/.Trash"
  mv "$apps/Kumoro.app" "$HOME/.Trash/Kumoro $(date +%Y-%m-%d-%H%M%S).app"
fi
ditto "$work/kumoro/build/Kumoro.app" "$apps/Kumoro.app"
echo "Kumoro is installed in $apps."
[[ -n "${KUMORO_APPS:-}" ]] || open "$apps/Kumoro.app"
