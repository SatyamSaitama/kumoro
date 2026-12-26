#!/bin/zsh
# Puts Kumoro in Applications. Run it again to update.
# It downloads the app that GitHub built from this code (.github/workflows/release.yml).
# To build it on this Mac instead, which needs Apple's Command Line Tools:  curl … | KUMORO_BUILD=1 zsh
set -euo pipefail
stop() { echo "$1" >&2; exit 1 }
[[ "$(uname -m)" == arm64 ]] || stop "Kumoro needs an Apple silicon Mac."
(( $(sw_vers -productVersion | cut -d. -f1) >= 14 )) || stop "Kumoro needs macOS 14 or later."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
app=""

if [[ -z "${KUMORO_BUILD:-}${KUMORO_SOURCE:-}" ]]; then
  zip=${KUMORO_ZIP:-https://github.com/SatyamSaitama/kumoro/releases/latest/download/Kumoro.zip}
  echo "Downloading Kumoro…"
  # curl's own exit code for "not found" differs between macOS versions, so look at the server's answer.
  if answer=$(curl -fsL --retry 3 -w '%{http_code}' "$zip" -o "$work/Kumoro.zip") &&
     answer=$(curl -fsL --retry 3 -w '%{http_code}' "$zip.sha256" -o "$work/Kumoro.zip.sha256"); then
    (cd "$work" && shasum -a 256 -c --status Kumoro.zip.sha256) || stop "The download was damaged. Please run this line again."
    ditto -x -k "$work/Kumoro.zip" "$work/ready"
    codesign --verify --strict "$work/ready/Kumoro.app" || stop "The download was damaged. Please run this line again."
    app="$work/ready/Kumoro.app"
  elif [[ "$answer" == 404 ]]; then
    echo "There's no ready-made app right now, so this Mac will build it."
  else
    stop "Couldn't download Kumoro. Check your internet connection and run this line again."
  fi
fi

if [[ -z "$app" ]]; then
  ready() { xcode-select -p && xcrun --find swift && xcrun --show-sdk-path } >/dev/null 2>&1
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "First, Kumoro needs Apple's free tools (about 2 GB). Click Install in the window that just opened."
    echo "Keep this window open. It carries on by itself when they're ready. (Closed the other one? Press Control C and paste the line again.)"
    xcode-select --install >/dev/null 2>&1 || true
    until ready; do sleep 5; done
  fi
  echo "Downloading Kumoro's code…"
  git clone --quiet --depth 1 "${KUMORO_SOURCE:-https://github.com/SatyamSaitama/kumoro.git}" "$work/kumoro"
  echo "Building it. This takes a few minutes…"
  (cd "$work/kumoro" && ./scripts/build_app.sh release >"$work/build.log" 2>&1) || { grep -E "error:" "$work/build.log" | sort -u >&2; tail -5 "$work/build.log" >&2; stop "The build failed." }
  app="$work/kumoro/build/Kumoro.app"
fi

apps=${KUMORO_APPS:-/Applications}
if [[ -d "$apps/Kumoro.app" ]]; then
  pkill -TERM -f "$apps/Kumoro.app/Contents/MacOS/" 2>/dev/null && sleep 2 || true
  mkdir -p "$HOME/.Trash"
  mv "$apps/Kumoro.app" "$HOME/.Trash/Kumoro $(date +%Y-%m-%d-%H%M%S).app"
fi
ditto "$app" "$apps/Kumoro.app"
echo "Kumoro is installed in $apps."
[[ -n "${KUMORO_APPS:-}" ]] || open "$apps/Kumoro.app"
