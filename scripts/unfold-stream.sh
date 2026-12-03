# The app's log stream in a Real unfold place, sourced by real-unfold-place.yml's unfold step (tested offline by
# scripts/test-unfold-stream.sh, with a fake xcrun). Bash; it reads the step's `out` (the place's folder) and `udid`.
#
#   stream_start          starts `simctl spawn <udid> log stream` for the app's reader lines, appending to
#                         $out/reader.log (simctl's own errors go to $out/stream.err); fails, writing $out/stream.fault,
#                         when it isn't running STREAM_SETTLE seconds later. A restart is noted, with its time, in
#                         $out/stream.restarts. Both go through scripts/log-stream.sh, as the UI test shards' stream does.
#   unit FN [ARGS...]     runs one unit of the unfolds (a launch, a round, the half open, an early unfold); see below
#   redo_from_folded      the step's own: brings the device back folded before a unit runs again
#
# Main's run 46657121020 at 141f5565 failed "Unfold at 0.83" (job 142687060666) "no unfold reached a spread (5 of 5
# begun)": the stream aborted at the first press (NSInternalInconsistencyException, "Invalid parameter not satisfying:
# devicePair", in CoreSimulator's -[SimDeviceSet addDevicePairAsync:]), so reader.log held only simctl's crash, though
# the app had reached the spread (its screenshot shows two columns). The app's lines between a stream's death and its
# restart are lost, so a unit the stream died in is never judged from what it did log: its lines move to
# $out/reader.partial.log, its mark comes off marks.log, and it runs once more, whole, on a new stream. The stream may
# die once in a place. A second death, or a stream that won't restart, is the runner's fault, not the app's: the unit
# fails, $out/stream.fault names it with simctl's signature ("simctl abort: <reason>"), scripts/unfold-verdicts.sh makes
# that the place's cause, and scripts/ci-retry.py retries the place on a fresh runner.

# shellcheck disable=SC2154 # out and udid are the step's (or the test's), set before this is sourced
LOG_STREAM_SETTLE="${STREAM_SETTLE:-2}"
# The start, the restart and the cause line are scripts/log-stream.sh's, shared with the UI test shards' stream.
# shellcheck source=scripts/log-stream.sh
. "$(dirname "${BASH_SOURCE[0]}")/log-stream.sh"
STREAM_PREDICATE='subsystem == "bot.ouro.gatefold" AND category == "reader"'
stream=""
stream_deaths=0

stream_alive() { log_stream_alive; }

# How the stream ended, for the cause line: "simctl abort: <its exception's reason>", or the signal or exit status with
# simctl's last line (scripts/log-stream.sh).
stream_signature() { log_stream_how; }

stream_fault() {
  echo "$1" > "$out/stream.fault"
  echo "::warning::$1"
}

stream_start() {
  local rc=0
  : >> "$out/reader.log"
  log_stream_start "$udid" "$STREAM_PREDICATE" "$out/reader.log" "$out/stream.err" || rc=$?
  stream=$LOG_STREAM
  [ "$rc" = 0 ] && return 0
  [ "$stream_deaths" -gt 0 ] || stream_fault "the app's log stream died at its start ($(stream_signature))"
  return 1
}

# The restart after a death, noted with its time in $out/stream.restarts (scripts/log-stream.sh).
stream_restart() {
  local rc=0
  log_stream_restart "$out/stream.restarts" || rc=$?
  stream=$LOG_STREAM
  return "$rc"
}

# Sets aside what the unit logged since `offset` bytes into reader.log, and the marks after its first `marks` lines.
stream_set_aside() {
  local offset=$1 marks=$2
  tail -c +"$((offset + 1))" "$out/reader.log" >> "$out/reader.partial.log"
  head -c "$offset" "$out/reader.log" > "$out/reader.log.kept" && mv "$out/reader.log.kept" "$out/reader.log"
  head -n "$marks" "$out/marks.log" > "$out/marks.log.kept" && mv "$out/marks.log.kept" "$out/marks.log"
}

# unit FN [ARGS...]: runs FN; when the stream is alive after it, returns FN's status. A unit that failed for its own
# reason (a launch, a stalled press, time) keeps that failure. When the stream died in it, its lines and mark are set
# aside, and it runs once more from folded on a new stream; a second death anywhere in the place, or no restart, fails it.
unit() {
  local offset marks rc first
  offset="$(wc -c < "$out/reader.log" | tr -d ' ')"
  marks="$(grep -c "" "$out/marks.log" 2>/dev/null || true)"
  "$@"; rc=$?
  stream_alive && return "$rc"
  first="$(stream_signature)"
  stream_set_aside "$offset" "${marks:-0}"
  if [ "$rc" != 0 ]; then
    echo "::warning::the app's log stream had died too ($first)"
    return "$rc"
  fi
  stream_deaths=$((stream_deaths + 1))
  if [ "$stream_deaths" -ge 2 ]; then
    stream_fault "the app's log stream died a second time ($first)"
    return 1
  fi
  echo "::warning::the app's log stream died ($first) during \`$*\`: its lines from that are set aside (reader.partial.log), and it runs again on a new stream"
  if ! stream_restart; then
    stream_fault "the app's log stream died ($first) and didn't restart ($(stream_signature))"
    return 1
  fi
  redo_from_folded || return 1
  offset="$(wc -c < "$out/reader.log" | tr -d ' ')"
  marks="$(grep -c "" "$out/marks.log" 2>/dev/null || true)"
  "$@"; rc=$?
  stream_alive && return "$rc"
  stream_deaths=$((stream_deaths + 1))
  stream_set_aside "$offset" "${marks:-0}"
  [ "$rc" = 0 ] || return "$rc"
  stream_fault "the app's log stream died a second time ($(stream_signature))"
  return 1
}
