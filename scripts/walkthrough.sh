#!/usr/bin/env bash
# Films the reading sync: runs LiveReadovaUITests against a Readova demo server
# and records the simulator into artifacts/readova-sync/walkthrough.mp4.
# Needs a finished `xcodebuild build-for-testing`; pass its -derivedDataPath.
# LISTNR_READOVA_URL, LISTNR_READOVA_TOKEN and LISTNR_READOVA_CODE come from
# the environment and belong into no file.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DERIVED="${1:?usage: scripts/walkthrough.sh <derivedDataPath>}"
: "${LISTNR_READOVA_URL:?}" "${LISTNR_READOVA_TOKEN:?}" "${LISTNR_READOVA_CODE:?}"
OUT=artifacts/readova-sync
TEMP="$(mktemp -d)"
RAW="$TEMP/raw.mp4"
mkdir -p "$OUT"

DEST_ID=$(xcrun simctl list devices | grep "iPhone 17 Pro (" | head -1 | grep -oE '[A-F0-9-]{36}')
xcrun simctl boot "$DEST_ID" 2>/dev/null || true
xcrun simctl bootstatus "$DEST_ID" -b >/dev/null
xcrun simctl status_bar "$DEST_ID" override --time "9:41" --batteryState charged --batteryLevel 100

xcrun simctl io "$DEST_ID" recordVideo --codec h264 --force "$RAW" &
RECORDER=$!
TEST_RUNNER_LISTNR_FILM=1 TEST_RUNNER_LISTNR_READOVA_URL="$LISTNR_READOVA_URL" \
TEST_RUNNER_LISTNR_READOVA_TOKEN="$LISTNR_READOVA_TOKEN" \
TEST_RUNNER_LISTNR_READOVA_CODE="$LISTNR_READOVA_CODE" xcodebuild test-without-building \
  -project Listnr.xcodeproj -scheme Listnr -destination "id=$DEST_ID" \
  -derivedDataPath "$DERIVED" -packageAuthorizationProvider netrc -parallel-testing-enabled NO \
  -only-testing:ListnrUITests/LiveReadovaUITests > "$TEMP/test.log" 2>&1 && RESULT=0 || RESULT=$?
kill -INT "$RECORDER"
wait "$RECORDER" || true
xcrun simctl status_bar "$DEST_ID" clear

# The test runner's own start is not part of the film: cut to the first and
# last seconds given in START and LENGTH, everything by default.
ffmpeg -v error -y -ss "${START:-0}" -i "$RAW" ${LENGTH:+-t "$LENGTH"} -an \
  -vf "scale=-2:1280,fps=30" -c:v libx264 -crf 24 -pix_fmt yuv420p -movflags +faststart "$OUT/walkthrough.mp4"
echo "[walkthrough] exit $RESULT, $(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT/walkthrough.mp4") s, raw film and log: $TEMP"
exit "$RESULT"
