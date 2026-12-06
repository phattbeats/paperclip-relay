#!/usr/bin/env bash
# test-ios.sh — run Paperclip Relay's unit tests on an iOS simulator.
#
# macOS only (it needs Xcode's simulator). CI runs it on a macOS runner; a
# human with a Mac runs it the same way.
#
# The simulator is picked the same way the screenshot jobs pick one: the
# first available iPhone. A destination that names a device the runner does
# not have fails the whole step for no useful reason.

set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$IOS_DIR/build"
mkdir -p "$BUILD_DIR"

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "test-ios.sh: missing dependency: $1" >&2
    exit 1
  }
}
need xcrun
need xcodebuild
need xcodegen

cd "$IOS_DIR"
xcodegen generate

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
for runtime, devices in data["devices"].items():
    if "iOS" not in runtime:
        continue
    for device in devices:
        if device.get("isAvailable") and device["name"].startswith("iPhone"):
            print(device["udid"])
            raise SystemExit
raise SystemExit("no iPhone simulator available")
')
echo "test-ios.sh: simulator $UDID"

xcrun simctl shutdown all >/dev/null 2>&1 || true
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b || true

set -o pipefail
xcodebuild test \
  -project Relay.xcodeproj \
  -scheme Relay \
  -configuration Debug \
  -destination "id=$UDID" \
  -derivedDataPath "$BUILD_DIR/DerivedDataTest" \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_REQUIRED=YES \
  CODE_SIGN_IDENTITY="-" | tee "$BUILD_DIR/xcodebuild-test.log"

echo "test-ios.sh: done"
