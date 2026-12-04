#!/bin/sh
# Probe only (not for main): an A/B of the app's log stream against no stream, test by test, on one runner.
#   probe-log-ab.sh <udid> <dir>   run in the background for the test step. Each "Test Case ... started" line in
#                                  <dir>/ui.log flips the arm: odd tests run with one `log stream` attached (as
#                                  scripts/ci-app-log.sh attaches today), even tests with none. The stream's lines go
#                                  to <dir>/stream.log; each flip is noted in <dir>/log-ab.txt with its time.
#   probe-log-ab.sh --close <dir>  ends it.
# After the tests, the close step collects the whole window with `log show` (no client attached while tests ran), so
# both arms' holds are read from the same source.
set -u
PREDICATE='subsystem == "bot.ouro.gatefold" OR (process == "runningboardd" AND eventMessage CONTAINS "bot.ouro.gatefold")
        OR (process == "Gatefold" AND subsystem == "com.apple.WebKit" AND category == "Process" AND eventMessage CONTAINS[c] "launch")'

if [ "${1:-}" = "--close" ]; then
  dir="$2"
  kill "$(cat "$dir/.log-ab.pid" 2>/dev/null)" 2>/dev/null || true
  kill "$(cat "$dir/.log-ab-stream.pid" 2>/dev/null)" 2>/dev/null || true
  pkill -f "log stream --style compact" 2>/dev/null || true
  echo "$(date '+%F %T') close" >> "$dir/log-ab.txt"
  exit 0
fi

udid="$1" dir="$2"
echo $$ > "$dir/.log-ab.pid"
: > "$dir/stream.log"
echo "$(date '+%F %T') start" > "$dir/log-ab.txt"
stream=""
n=0
start_stream() {
  [ -z "$stream" ] || return 0
  xcrun simctl spawn "$udid" log stream --style compact --predicate "$PREDICATE" >> "$dir/stream.log" 2>> "$dir/stream.err" &
  stream=$!
  echo "$stream" > "$dir/.log-ab-stream.pid"
}
stop_stream() {
  [ -n "$stream" ] || return 0
  kill "$stream" 2>/dev/null
  wait "$stream" 2>/dev/null
  stream=""
}
# The first test's launch comes before its "started" line reaches the log, so the stream arm goes first.
start_stream
while [ ! -e "$dir/ui.log" ]; do sleep 1; done
tail -n +1 -F "$dir/ui.log" 2> /dev/null | while IFS= read -r line; do
  case "$line" in
    "Test Case '-["*"]' started.") ;;
    *) continue ;;
  esac
  n=$((n + 1))
  test="$(printf '%s\n' "$line" | sed -E "s/^Test Case '-\[GatefoldUITests\.([^]]*)\]' started\./\1/")"
  if [ $((n % 2)) = 1 ]; then arm=stream; start_stream; else arm=none; stop_stream; fi
  echo "$(date '+%F %T') $arm $n $test" >> "$dir/log-ab.txt"
done
