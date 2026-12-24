#!/bin/bash
set -uo pipefail
caffeinate -dimsu &
awake=$!
out=target/addr; mkdir -p "$out"; sw_vers -productVersion; uname -m
(HOMEBREW_NO_AUTO_UPDATE=1 brew install -q tesseract > /dev/null 2>&1; tesseract --version 2>&1 | head -1) &
jobs=$!
for v in 0.2.53 0.2.52; do curl -fsSL --retry 3 -o "$RUNNER_TEMP/$v.dmg" "https://github.com/ardia-browser/ardia/releases/download/v$v/Ardia-$v.dmg" & jobs="$jobs $!"; done; wait $jobs
for v in 0.2.53 0.2.52; do shasum -a 256 "$RUNNER_TEMP/$v.dmg" | cut -c1-20; node addr-mac/check.mjs "$v" "$RUNNER_TEMP/$v.dmg" "$out" 2>&1 | cut -c1-900; done
find "$out" -name "*.log" -size +300k -delete
kill $awake
echo finished
