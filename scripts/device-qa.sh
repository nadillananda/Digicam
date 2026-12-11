#!/bin/zsh
# On-device QA walk-through. Builds a debug Digicam, installs it on the
# connected iPhone, runs the QA autopilot (-qaJourney), and copies its log,
# preview frames, UI snapshots and captured photo to ./qa-out.
#
# Usage: scripts/device-qa.sh [device-udid]
# Needs: the phone unlocked, Developer Mode on, and the developer certificate
# trusted on the phone (Settings → General → VPN & Device Management).
set -euo pipefail
cd "$(dirname "$0")/.."

DEVICE="${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && /connected|available/ {print $3; exit}')}"
[[ -n "$DEVICE" ]] || { echo "No connected iPhone found."; exit 1; }
BUNDLE=com.nadilla.digicam

echo "==> Building for $DEVICE"
xcodegen generate >/dev/null
# Built per target with the plain iOS SDK so it works even when Xcode's
# simulator runtime is not installed. The asset catalog (app icon) needs a
# simulator runtime to compile, so it is left out of this QA build.
xcodebuild -project Digicam.xcodeproj -target Digicam -sdk iphoneos -configuration Debug \
  -allowProvisioningUpdates EXCLUDED_SOURCE_FILE_NAMES=Assets.xcassets \
  ASSETCATALOG_COMPILER_APPICON_NAME= build | grep -E 'error:|BUILD (SUCCEEDED|FAILED)'

echo "==> Installing"
# Close a running copy first; installing over a live process can fail.
xcrun devicectl device process terminate --device "$DEVICE" --pid \
  "$(xcrun devicectl device info processes --device "$DEVICE" 2>/dev/null | awk '/Digicam.app\/Digicam/ {print $1; exit}')" \
  >/dev/null 2>&1 || true
xcrun devicectl device install app --device "$DEVICE" build/Debug-iphoneos/Digicam.app >/dev/null

echo "==> Running the walk-through (about 2 minutes)"
# The console stream from devicectl drops after about a minute, so it is
# only kept as a best-effort log; completion is detected by polling the
# app's own results (journey.txt is written last).
RUN_ID=$(date +%s)
xcrun devicectl device process launch --console --terminate-existing \
  --device "$DEVICE" "$BUNDLE" -- -qaJourney -qaRun "$RUN_ID" > qa-console.log 2>&1 &
LAUNCH_PID=$!
rm -rf qa-out && mkdir -p qa-out
for _ in {1..40}; do
  sleep 6
  xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE" --source Documents/qa/journey.txt --destination qa-out/journey.txt \
    >/dev/null 2>&1 && grep -q "run=$RUN_ID" qa-out/journey.txt && break
  rm -f qa-out/journey.txt   # an older run's log; keep waiting
done
kill $LAUNCH_PID 2>/dev/null || true
[[ -f qa-out/journey.txt ]] || { echo "The walk-through did not finish."; cat qa-console.log; exit 1; }

echo "==> Copying results to qa-out/"
xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
  --domain-identifier "$BUNDLE" --source Documents/qa --destination qa-out >/dev/null
grep -E 'QA:|Digicam:' qa-console.log > qa-out/console.txt || true
echo "Done. Log: qa-out/journey.txt"
