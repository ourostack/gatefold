#!/bin/sh
# Probe (not to merge): RootView.tapTour, launched with no XCTest (so accessibility stays off), <rounds> fresh launches.
#   probe-tap-tour.sh <udid> <Gatefold.app> <reader.log> <rounds>
set -u
udid="$1"; app="$2"; log="$3"; rounds="$4"
id=bot.ouro.gatefold
xcrun simctl install "$udid" "$app" || { echo "probe-tap-tour: the install failed"; exit 0; }
# Each page process's CPU, every 200 ms, for the launches after each tap (scripts/probe-webcpu.py).
cpu="$(dirname "$log")/webcpu.log"; stop="$(dirname "$log")/webcpu.stop"
nohup python3 -I scripts/probe-webcpu.py sample "$cpu" "$stop" > /dev/null 2>&1 &
round=1
while [ "$round" -le "$rounds" ]; do
  before=$(grep -c "taptour: done" "$log" 2>/dev/null || true)
  echo "$(date -u +%T) probe-tap-tour: round $round"
  xcrun simctl launch --terminate-running-process "$udid" "$id" -GatefoldUITest YES -GatefoldFakeCloud YES \
    -GatefoldSkipWelcome YES -GatefoldSignedIn YES -GatefoldNoLatency YES -GatefoldReset YES -GatefoldDownloadAll YES \
    -GatefoldTapTour gutenberg-moby-dick > /dev/null || { echo "probe-tap-tour: the launch failed"; exit 0; }
  t0=$(date +%s)
  while [ "$(grep -c "taptour: done" "$log" 2>/dev/null || true)" -le "${before:-0}" ] && [ $(($(date +%s) - t0)) -lt 420 ]; do sleep 2; done
  echo "$(date -u +%T) probe-tap-tour: round $round ended after $(($(date +%s) - t0)) s"
  xcrun simctl terminate "$udid" "$id" > /dev/null 2>&1
  sleep 3
  round=$((round + 1))
done
grep "taptour:" "$log" | sed -E 's/^.*taptour: /TAPTOUR /'
touch "$stop"
python3 -I scripts/probe-webcpu.py report "$cpu" "$log"
exit 0
