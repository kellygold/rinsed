#!/bin/bash
# Drives the built app the way assistive technology does and checks what a person would see.
# Needs: a local build (./make_app.sh), both models installed or linked, and Accessibility permission for the
# terminal running this. The app is opened in the background and is not brought to the front.
#   usage: scripts/ui-check.sh <a one-page PDF with a section the prompt can act on> <details.json>
set -uo pipefail
cd "$(dirname "$0")/.."
PDF=${1:?a PDF}; DETAILS=${2:?a details file}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
mkdir -p .build-ui
[ .build-ui/ax -nt scripts/ui/ax.swift ] || swiftc -O scripts/ui/ax.swift -o .build-ui/ax
OUT=$(mktemp -d); NAME=$(basename "$PDF")
PID=""
# the temporary folder holds a redacted copy and, near the end, a plain copy of the input: never leave it behind
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -rf "$OUT"' EXIT
# The settings are given for this run only, so the check neither depends on nor changes how the app was last left.
open -g -n build/Rinsed.app --args -doc "$PDF" -profile "$DETAILS" -exportTo "$OUT" -level 2 -visibleKinds "()" -welcomed YES
sleep 4
PID=$(pgrep -n -f "Rinsed.app/Contents/MacOS/Rinsed"); AX=".build-ui/ax $PID"
fails=0
ok() { echo "PASS  $1"; }
no() { echo "FAIL  $1"; fails=$((fails + 1)); }
count() { $AX find "$1" | head -1; }
hidden() { $AX find "Document $NAME" | sed -n 2p | sed 's/.*, \([0-9,]*\) hidden.*/\1/' | tr -d ,; }
waitfor() { for _ in $(seq 1 60); do [ "$(count "$1")" != 0 ] && return 0; sleep 2; done; return 1; }
windows() { $AX tree 2>/dev/null | grep -c '^ Window:'; }

# With the screen locked, macOS shows assistive tools no windows at all, and every check below would fail for the
# wrong reason. Say so instead.
w=$(windows)
if [ "$w" = 0 ]; then kill "$PID" 2>/dev/null; rm -rf "$OUT"; echo "No window is visible to the checks. If the screen is locked, unlock it and run this again."; exit 3; fi
[ "$w" = 1 ] && ok "one window at launch" || no "$w windows at launch"

waitfor "Saved and read back" && ok "read, exported and checked: $($AX find 'Saved and read back' | sed -n 2p | cut -c18-90)" || no "export was not reported as checked"
[ -s "$OUT/${NAME%.pdf} (redacted).pdf" ] && ok "the redacted file exists" || no "no redacted file"

$AX press "Settings, " >/dev/null; sleep 1
[ "$(count 'Number finder')" != 0 ] && ok "Settings opens from the rail" || no "Settings from the rail"
$AX press "Done" >/dev/null; sleep 1
$AX menu "Settings…" >/dev/null; sleep 1
[ "$(count 'Number finder')" != 0 ] && ok "Settings opens from the menu" || no "Settings from the menu"
$AX press "Done" >/dev/null; sleep 1

$AX press "By type" >/dev/null; sleep 1; t=$(count ' items, expanded')
$AX press "By page" >/dev/null; sleep 1; p=$(count ' items, expanded')
[ "$t" -gt 1 ] && [ "$p" = 1 ] && ok "Found groups by type ($t groups) and by page ($p)" || no "grouping ($t / $p)"
rows=$(count ', page 1, '); $AX press "Collapse all" >/dev/null; sleep 1; c=$(count ', page 1, ')
$AX press "Expand all" >/dev/null; sleep 1; e=$(count ', page 1, ')
[ "$c" = 0 ] && [ "$e" = "$rows" ] && ok "Collapse all and Expand all ($rows rows)" || no "collapse ($rows / $c / $e)"

h0=$(hidden); $AX press "Emails, " >/dev/null; sleep 1; h1=$(hidden); $AX press "Emails on the page" >/dev/null; sleep 1; h2=$(hidden)
[ "$h1" = $((h0 - 1)) ] && [ "$h2" = "$h0" ] && ok "an item toggles from the list and from the page" || no "toggle ($h0 / $h1 / $h2)"

$AX type "What should change?" "don't redact the transactions" >/dev/null
if waitfor "Unredacted "; then
  h3=$(hidden); [ "$h3" -lt "$h0" ] && ok "prompt bar: $($AX find 'Unredacted ' | sed -n 2p | cut -c18-120)" || no "prompt changed nothing"
  $AX press "Undo" >/dev/null; sleep 1; [ "$(hidden)" = "$h0" ] && ok "Undo put everything back" || no "undo ($(hidden) vs $h0)"
else no "the prompt bar gave no reply"; fi

# Last, because it adds a second document: a PDF opened from Finder or dropped on the Dock icon joins this window.
cp "$PDF" "$OUT/opened with the app.pdf"   # a copy: the same file again would not be added twice
docs=$(count "Document "); open -g -a "$PWD/build/Rinsed.app" "$OUT/opened with the app.pdf"; sleep 3
[ "$(windows)" = 1 ] && [ "$(count "Document ")" -gt "$docs" ] && ok "a PDF opened with the app joins the one window" || no "opening a PDF with the app ($(windows) windows, $docs -> $(count "Document ") documents)"

kill "$PID" 2>/dev/null; rm -rf "$OUT"
echo; [ "$fails" = 0 ] && echo "all checks passed" || echo "$fails checks FAILED"; exit "$fails"
