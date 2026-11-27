#!/bin/bash
# Runs every automated check for the project:
#   1. unit tests for the sign-in, renewal and streaming logic
#   2. the watch UI tests (demo mode: no account, no network)
#   3. the full flow on a paired iPhone + Apple Watch simulator against the
#      local mock service, driven with real taps:
#        - first sign-in while the watch app is closed (the system wakes it)
#        - reconnecting while the watch app is open
#        - asking through the service, renewing tokens, signing out
#
# Usage: Tools/run_checks.sh            (needs Xcode, python3 and openssl)
set -uo pipefail
cd "$(dirname "$0")/.."

PORT="${MOCK_PORT:-8787}"
DERIVED="$PWD/.build-checks"
LOGS="$DERIVED/logs"
SIGN_IN="WristAskUITests/SignInFlowTests/testSignInAgainstTheMockConnectsTheWatch"
mkdir -p "$LOGS"
failures=0

step() { printf '\n== %s\n' "$1"; }
report() {  # report <name> <exit status> <log>
    if [ "$2" -eq 0 ]; then
        echo "   PASS  $1"
    else
        echo "   FAIL  $1   (see $3)"
        failures=$((failures + 1))
        grep -E "Test Case .* failed|error: " "$3" | sort -u | tail -4 | sed 's/^/         /'
    fi
}
xcode() {  # xcode <action> <scheme> <destination id> <log> [extra xcodebuild arguments…]
    local action="$1" scheme="$2" id="$3" log="$4"
    shift 4
    xcodebuild "$action" -project WristAsk.xcodeproj -scheme "$scheme" -configuration Debug \
        -destination "id=$id" -derivedDataPath "$DERIVED" "$@" > "$log" 2>&1
}

step "Unit tests"
(cd WristAskCore && swift test) > "$LOGS/unit.log" 2>&1
test_result=$?
report "WristAskCore ($(grep -oE 'Executed [0-9]+ tests' "$LOGS/unit.log" | tail -1 | grep -oE '[0-9]+') tests)" "$test_result" "$LOGS/unit.log"

step "Finding a paired iPhone + Apple Watch simulator"
read -r PHONE WATCH < <(xcrun simctl list pairs -j | python3 -c '
import json, sys
pairs = list(json.load(sys.stdin)["pairs"].values())
usable = [p for p in pairs if "unavailable" not in (p["phone"]["state"] + p["watch"]["state"]).lower()]
# Prefer a pair that is already running.
usable.sort(key=lambda p: (p["phone"]["state"] != "Booted") + (p["watch"]["state"] != "Booted"))
if usable:
    print(usable[0]["phone"]["udid"], usable[0]["watch"]["udid"])
')
if [ -z "${WATCH:-}" ]; then
    echo "   No paired simulators found. Create a pair in Xcode > Devices and Simulators."
    exit 1
fi
echo "   iPhone $PHONE  +  Watch $WATCH"
xcrun simctl boot "$PHONE" >/dev/null 2>&1
xcrun simctl boot "$WATCH" >/dev/null 2>&1
xcrun simctl bootstatus "$PHONE" -b >/dev/null 2>&1
xcrun simctl bootstatus "$WATCH" -b >/dev/null 2>&1

step "Building and installing both apps"
xcode build-for-testing WristAsk "$PHONE" "$LOGS/build-phone.log"
report "iPhone app (with the watch app inside)" $? "$LOGS/build-phone.log"
xcode build-for-testing WristAskWatch "$WATCH" "$LOGS/build-watch.log"
report "Watch app" $? "$LOGS/build-watch.log"
if [ "$failures" -ne 0 ]; then exit "$failures"; fi
PHONE_BUILD="$DERIVED/Build/Products/Debug-iphonesimulator/WristAsk.app"
WATCH_BUILD="$DERIVED/Build/Products/Debug-watchsimulator/WristAskWatch.app"
PHONE_APP=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PHONE_BUILD/Info.plist") || exit 1
WATCH_APP=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$WATCH_BUILD/Info.plist") || exit 1
xcrun simctl terminate "$PHONE" "$PHONE_APP" >/dev/null 2>&1
xcrun simctl terminate "$WATCH" "$WATCH_APP" >/dev/null 2>&1
# Installing early gives the simulators time to notice that the two apps belong together.
xcrun simctl install "$WATCH" "$WATCH_BUILD"
xcrun simctl install "$PHONE" "$PHONE_BUILD"

step "Watch UI tests (demo mode)"
xcode test-without-building WristAskWatch "$WATCH" "$LOGS/watch-ui.log" \
    -skip-testing:WristAskWatchUITests/WatchMockIntegrationTests
test_result=$?
report "WristAskWatchUITests ($(grep -oE 'Executed [0-9]+ tests' "$LOGS/watch-ui.log" | tail -1 | grep -oE '[0-9]+') tests)" "$test_result" "$LOGS/watch-ui.log"

step "Full flow against the mock service"
cleanup() {
    kill "$MOCK_PID" >/dev/null 2>&1
    wait "$MOCK_PID" 2>/dev/null
    xcrun simctl spawn "$PHONE" launchctl unsetenv WRISTASK_MOCK_PORT >/dev/null 2>&1
    xcrun simctl spawn "$WATCH" launchctl unsetenv WRISTASK_MOCK_PORT >/dev/null 2>&1
}
python3 Tools/mock_openai.py --port "$PORT" --access-ttl 45 > "$LOGS/mock.log" 2>&1 &
MOCK_PID=$!
trap cleanup EXIT
for _ in $(seq 1 20); do
    curl -s -o /dev/null --max-time 1 "http://127.0.0.1:$PORT/.well-known/jwks.json" && break
    sleep 0.5
done
# Point every Debug launch in these two simulators at the mock, including the
# launches the system makes on its own. Undone again when this script exits.
xcrun simctl spawn "$PHONE" launchctl setenv WRISTASK_MOCK_PORT "$PORT"
xcrun simctl spawn "$WATCH" launchctl setenv WRISTASK_MOCK_PORT "$PORT"

# The watch app is opened once, signed out, so it can offer a sign-in request; then it is closed.
xcrun simctl launch "$WATCH" "$WATCH_APP" -resetAccount YES >/dev/null
sleep 10
xcrun simctl terminate "$WATCH" "$WATCH_APP" >/dev/null 2>&1

TEST_RUNNER_MOCK_PORT="$PORT" xcode test-without-building WristAsk "$PHONE" "$LOGS/phone-first.log"
report "First sign-in with real taps while the watch app is closed" $? "$LOGS/phone-first.log"

xcrun simctl launch "$WATCH" "$WATCH_APP" -planNoticeShown YES >/dev/null
sleep 6
TEST_RUNNER_MOCK_PORT="$PORT" xcode test-without-building WristAsk "$PHONE" "$LOGS/phone-again.log" -only-testing:"$SIGN_IN"
report "Reconnecting while the watch app is open" $? "$LOGS/phone-again.log"

TEST_RUNNER_MOCK_PORT="$PORT" xcode test-without-building WristAskWatch "$WATCH" "$LOGS/watch-mock.log" \
    -only-testing:WristAskWatchUITests/WatchMockIntegrationTests
report "Watch asks through the service, then signs out" $? "$LOGS/watch-mock.log"

echo
echo "   What the mock service saw:"
grep -E "new registration|re-authorization|PKCE ok|tokens rotated|response.completed|revoked|invalid|reused|-> 4" "$LOGS/mock.log" \
    | sed -E 's/^[0-9:]+ +-> //; s/oaiapp_mock_[A-Za-z0-9_-]+/<client>/g; s/urn:uuid:[0-9a-f-]+…?/<host>/g; s/, [0-9]+ input items//' \
    | sort | uniq -c | sed 's/^/     /'

echo
if [ "$failures" -eq 0 ]; then
    echo "All checks passed."
else
    echo "$failures check(s) failed. Logs are in $LOGS"
fi
exit "$failures"
