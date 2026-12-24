#!/bin/bash
variant=fix ios=27
while [[ "$1" == *=* ]]; do case "$1" in VARIANT=*) variant=${1#*=};; IOS=*) ios=${1#*=};; HOGS=*|REPEAT=*|TESTS=*) export "$1";; *) export "TEST_RUNNER_$1";; esac; shift; done
export TEST_RUNNER_STOP_VARIANT="$variant"
[ -n "$TESTS" ] && cp "probe-15876/Tests.$TESTS.txt" apps/iphone/ArdiaRuntime/Tests/ArdiaRuntimeTests/PageTitleCommitTests.swift
cp "probe-15876/WebTab.$variant.swift.txt" apps/iphone/ArdiaUI/Sources/ArdiaWeb/Host/WebTab.swift || exit 1
[[ "$variant" = plain* ]] && rm apps/iphone/ArdiaRuntime/Tests/ArdiaRuntimeTests/StopProbe.swift
X=/Applications/Xcode_27.1.app
export DEVELOPER_DIR="$X/Contents/Developer"
W="${RUNNER_TEMP:-/tmp}/w15876"; mkdir -p "$W"
if [ "$ios" = 26 ]; then
  xcodebuild -downloadPlatform iOS -buildVersion 26.5 > "$W/dl.log" 2>&1 || { tail -c 400 "$W/dl.log"; exit 1; }
  xcrun simctl create "iPhone fast26" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-5 || exit 1
fi
D="$(xcrun simctl list devices available -j | python3 -I -c 'import json,sys; v=sys.argv[1]; d=json.load(sys.stdin)["devices"]; print(sorted((k,x["udid"]) for k,l in d.items() if "iOS-"+v+"-" in k for x in l if x["name"].startswith("iPhone"))[-1])' "$ios")" || { echo "error: no iOS $ios simulator"; xcrun simctl list runtimes; exit 1; }
echo "PROBE DEVICE $variant $X $D"
D="$(sed "s/.*, '\(.*\)')/\1/" <<<"$D")"
xcrun simctl boot "$D" >/dev/null 2>&1 &
rustup target add aarch64-apple-ios-sim
scripts/mobile/build-core.sh --force --sim-only --profile mobile-ci > "$W/core.log" 2>&1 || { tail -40 "$W/core.log"; exit 1; }
cd apps/iphone/ArdiaRuntime
only=(); for t in "$@"; do only+=("-only-testing:ArdiaRuntimeTests/$t"); done
if [ -n "$HOGS" ]; then (until pgrep -x xctest >/dev/null; do sleep 0.5; done; for i in $(seq $HOGS); do yes > /dev/null & done; sleep 5; echo "PROBE LOAD $(sysctl -n vm.loadavg)"; wait) & fi
xcodebuild test -scheme ArdiaRuntime SWIFT_SUPPRESS_WARNINGS=NO -destination "id=$D" -derivedDataPath "$W/dd" COMPILER_INDEX_STORE_ENABLE=NO $REPEAT "${only[@]}" > "$W/test.log" 2>&1
rc=$?
grep -E "PROBE|timed out|error:|✔|✘|◇ Suite|TEST (FAILED|SUCCEEDED)|Test run" "$W/test.log" | cut -c1-700
[ $rc = 0 ] || tail -30 "$W/test.log" | cut -c1-400
pkill -x yes; exit $rc
