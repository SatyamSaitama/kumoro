#!/bin/zsh
# Runs the Swift Testing suite with Command Line Tools only (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")/.."
DEV=/Library/Developer/CommandLineTools/Library/Developer
swift test -Xswiftc -F$DEV/Frameworks -Xlinker -F$DEV/Frameworks \
  -Xlinker -rpath -Xlinker $DEV/Frameworks -Xlinker -rpath -Xlinker $DEV/usr/lib "$@"
