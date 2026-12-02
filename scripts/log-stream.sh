# The app's log stream from a simulator, started and restarted the one way: sourced by scripts/unfold-stream.sh (a Real
# unfold place) and scripts/ci-app-log.sh (a UI test shard). POSIX sh, so the shard's `sh` and the place's bash both
# load it.
#
#   log_stream_start UDID PREDICATE OUT ERR   starts `simctl spawn UDID log stream` in the background: its lines appended
#                                             to OUT (a file, or /dev/stdout for a pipe), simctl's own errors to ERR
#                                             (emptied first). Sets LOG_STREAM to its pid. Succeeds when it is still
#                                             running LOG_STREAM_SETTLE seconds later.
#   log_stream_alive                          whether it still runs
#   log_stream_wait                           waits for it to end (once; its status is kept in LOG_STREAM_STATUS)
#   log_stream_how                            how it ended, for a cause line: "simctl abort: <its exception's reason>",
#                                             or the signal or exit status with simctl's last line
#   log_stream_restart NOTES                  writes "<time> the app's log stream died (<how>); restarting" to NOTES and
#                                             starts it again as last started; succeeds as log_stream_start does
#
# Main's run 46657121020 at 141f5565 (Real unfold 0.83, job 142687060666): the stream aborted at a press ("Invalid
# parameter not satisfying: devicePair", in CoreSimulator's -[SimDeviceSet addDevicePairAsync:]), and nothing read the
# app's lines after it. A restart gets them back from then on.

XCRUN="${XCRUN:-xcrun}"
LOG_STREAM_SETTLE="${LOG_STREAM_SETTLE:-2}"
LOG_STREAM=""
LOG_STREAM_STATUS=""
LOG_STREAM_HOW=""

log_stream_start() {
  LOG_STREAM_UDID="$1" LOG_STREAM_PREDICATE="$2" LOG_STREAM_OUT="$3" LOG_STREAM_ERR="$4"
  : > "$LOG_STREAM_ERR"
  LOG_STREAM_STATUS="" LOG_STREAM_HOW=""
  "$XCRUN" simctl spawn "$LOG_STREAM_UDID" log stream --style compact --predicate "$LOG_STREAM_PREDICATE" \
    >> "$LOG_STREAM_OUT" 2>> "$LOG_STREAM_ERR" &
  LOG_STREAM=$!
  sleep "$LOG_STREAM_SETTLE"
  log_stream_alive
}

log_stream_alive() {
  # A child that has died but isn't reaped yet still answers kill -0: its state says so (Z).
  [ -n "$LOG_STREAM" ] && [ -z "$LOG_STREAM_STATUS" ] && kill -0 "$LOG_STREAM" 2>/dev/null \
    && ! ps -o stat= -p "$LOG_STREAM" 2>/dev/null | grep -q Z
}

# Its own names (log_stream_*), not `local`, which POSIX sh lacks: a sourcing script's variables stay its own.
log_stream_wait() {
  [ -z "$LOG_STREAM_STATUS" ] || return 0
  log_stream_status=0
  wait "$LOG_STREAM" 2>/dev/null || log_stream_status=$?
  LOG_STREAM_STATUS=$log_stream_status
}

log_stream_how() {
  if [ -z "$LOG_STREAM_HOW" ]; then
    log_stream_wait
    case "$LOG_STREAM_STATUS" in
      134) log_stream_how_="simctl abort" ;;
      *) if [ "$LOG_STREAM_STATUS" -gt 128 ]; then log_stream_how_="simctl signal $((LOG_STREAM_STATUS - 128))"
         else log_stream_how_="simctl exit $LOG_STREAM_STATUS"; fi ;;
    esac
    log_stream_reason="$(sed -nE "s/.*reason: '(.*)'.*/\1/p" "$LOG_STREAM_ERR" 2>/dev/null | tail -1)"
    [ -n "$log_stream_reason" ] || log_stream_reason="$(grep -v '^[[:space:]]*$' "$LOG_STREAM_ERR" 2>/dev/null | tail -1 | cut -c1-160)"
    LOG_STREAM_HOW="$log_stream_how_: ${log_stream_reason:-no message}"
  fi
  echo "$LOG_STREAM_HOW"
}

log_stream_restart() {
  echo "$(date -u +%T) the app's log stream died ($(log_stream_how)); restarting" >> "$1"
  log_stream_start "$LOG_STREAM_UDID" "$LOG_STREAM_PREDICATE" "$LOG_STREAM_OUT" "$LOG_STREAM_ERR"
}
