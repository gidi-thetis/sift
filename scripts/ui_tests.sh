#!/bin/bash
# Runs the end-to-end UI tests in a real Sift window.
#
#   scripts/ui_tests.sh            # all tests
#   scripts/ui_tests.sh rename     # only tests whose name contains "rename"
#
# The app works in a temporary folder with a stand-in Trash, a private clipboard and its own
# defaults domain, so your files, Trash, clipboard and settings are left alone. The window
# appears for about a minute; avoid typing into it while the tests run.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build_app.sh debug >/dev/null
WORK="$(mktemp -d -t sift-uitests)"
OUT="$WORK.log"
trap 'rm -rf "$WORK" "$OUT"; defaults delete local.sift.browser.uitests >/dev/null 2>&1 || true' EXIT

ARGS=(--ui-tests "$WORK")
[ $# -gt 0 ] && ARGS+=(--only "$1")

# Launched through LaunchServices so the app becomes active (Quick Look and sheets need that).
open -n -W --stdout "$OUT" --stderr /dev/null build/Sift.app --args "${ARGS[@]}"
cat "$OUT"
grep -q "^UITESTS: .* 0 failed" "$OUT"
