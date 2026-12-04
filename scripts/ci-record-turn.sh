#!/bin/sh
# Probe only: records the simulator's composited screen around each turn of the device in ReopenPictureTurnUITests.
# The test prints "TURNVIDEO start attempt N" and relaunches the app 2 s later and turns it soon after; this records 60 s from there.
#   ci-record-turn.sh <udid> <ui.log> <out dir>   run in the background for the whole test step
set -u
udid="$1"
log="$2"
out="$3"
mkdir -p "$out"
tail -n 0 -F "$log" 2> /dev/null | while IFS= read -r line; do
  case "$line" in
    *"TURNVIDEO start attempt "*) ;;
    *) continue ;;
  esac
  n="$(printf '%s\n' "$line" | sed -n -E 's/.*TURNVIDEO start attempt ([0-9]+).*/\1/p')"
  file="$out/turn-video-attempt$n.mp4"
  echo "$(date -u +%T.%N) recording attempt $n to $file"
  xcrun simctl io "$udid" recordVideo --codec h264 --force "$file" > "$out/turn-video-attempt$n.log" 2>&1 &
  rec=$!
  sleep 60
  kill -INT "$rec"
  wait "$rec"
  echo "$(date -u +%T.%N) stopped attempt $n: $(ls -l "$file" 2> /dev/null)"
done
