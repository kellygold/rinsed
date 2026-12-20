#!/bin/bash
# Makes the Mac App Store screenshots (2880×1800, no transparency) from the local build, on a made-up document.
# Needs what scripts/ui-check.sh needs: a local build (./make_app.sh), both models, Accessibility permission for
# the terminal, and an unlocked screen. The app is opened in the background and is not brought to the front.
#   usage: scripts/appstore/screenshots.sh <a one-page PDF of made-up details> <details.json> [folder to write to]
set -uo pipefail
cd "$(dirname "$0")/../.."
PDF=${1:?a PDF}; DETAILS=${2:?a details file}; OUT=${3:-build/appstore-listing/screenshots}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
mkdir -p .build-ui "$OUT"
[ .build-ui/ax -nt scripts/ui/ax.swift ] || swiftc -O scripts/ui/ax.swift -o .build-ui/ax
[ .build-ui/frame -nt scripts/appstore/frame.swift ] || swiftc -O scripts/appstore/frame.swift -o .build-ui/frame
TMP=$(mktemp -d); PID=""
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -rf "$TMP"' EXIT   # the folder holds a redacted copy
launch() {
  open -g -n build/Rinsed.app --args -doc "$PDF" -profile "$DETAILS" -level 2 -visibleKinds "()" -welcomed YES "$@"
  sleep 4; PID=$(pgrep -n -f "build/Rinsed.app/Contents/MacOS/Rinsed")
  [ "$(.build-ui/ax "$PID" tree 2>/dev/null | grep -c '^ Window:')" != 0 ] || { echo "No window is visible: is the screen locked?"; exit 1; }
}
waitfor() { for _ in $(seq 1 90); do [ "$(.build-ui/ax "$PID" find "$1" | head -1)" != 0 ] && return 0; sleep 2; done; echo "never saw: $1"; exit 1; }
shot() {
  sleep 1.5
  screencapture -x -o -l "$(.build-ui/frame --window "$PID")" "$TMP/$1.png" && .build-ui/frame "$TMP/$1.png" "$OUT/$1.png" && echo "wrote $OUT/$1.png"
}
launch; waitfor " hidden"; shot 1-found
.build-ui/ax "$PID" type "What should change?" "don't redact the transactions" >/dev/null; waitfor "Unredacted "; shot 2-assistant
kill "$PID"; sleep 1
launch -exportTo "$TMP"; waitfor "Saved and read back"; shot 3-exported
