#!/bin/sh
# Probe only, never merged: lists every `log` process (the simulator's ones run as the Mac's own processes, from the
# runtime's root) and every `simctl spawn`, with their parents and ages, and the simulator's launchd jobs that name log.
#   probe-log-procs.sh <udid> <label>            one listing, to stdout
#   probe-log-procs.sh <udid> --every <s> <file> a listing every <s> seconds, appended to <file>, until killed
set -u
udid="$1"
list() {
  echo "=== $(date -u +%T) $1"
  ps -axo pid=,ppid=,etime=,command= | awk '
    $4 ~ /(^|\/)awk$/ { next }
    $4 ~ /(^|\/)log$/ || /simctl spawn/ || $4 ~ /(^|\/)(diagnosticd|logd_sim|logd)$/ || /xcodebuild test-without-building/ {
      sub(/^ +/, ""); print "  " $0 }'
  echo "  simulator launchctl jobs naming log or diagnos:"
  xcrun simctl spawn "$udid" launchctl list 2>/dev/null | awk 'tolower($0) ~ /log|diagnos/ { print "    " $0 }'
}
if [ "${2:-}" = "--every" ]; then
  while :; do
    list "sample" >> "$4"
    sleep "$3"
  done
fi
list "$2"
