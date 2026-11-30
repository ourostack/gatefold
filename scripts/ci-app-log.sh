#!/bin/sh
# Keeps the app's logs as a shard runs, from one `log stream` in the simulator (gatefold#39, #76, #72):
#   ci-app-log.sh <udid> <dir>   run in the background; writes <dir>/place.log, rb.log and reader.log, and starts the
#                                stream again whenever it ends (`keep`), so a simulator shut down or booted again
#                                after it began never leaves the shard without its logs
#   ci-app-log.sh --split <dir>  the same split, of compact log lines on stdin
#   ci-app-log.sh --selftest
# Each `log stream` is one more client the simulator's diagnosticd matches every message against, and the shards
# had three; on a 3-CPU runner diagnosticd was the busiest process in the test step after the app and its tests.
# One stream now carries all three and is split here:
#   place.log   the app's place lines (file and progression only)
#   rb.log      runningboardd's lines about the app: why the system ended it, if it did
#   reader.log  the reader's own lines (launch-jump landings among them), which ci-hang-sample.sh watches
# Lines carrying the page's text are dropped from the app's two (runningboardd's carry none), and so are a
# multi-line message's later lines, which carry no subsystem to judge them by.
set -u

split() {
  dir="$1"
  : >> "$dir/place.log"; : >> "$dir/rb.log"; : >> "$dir/reader.log"
  awk -v place="$dir/place.log" -v rb="$dir/rb.log" -v reader="$dir/reader.log" '
    $4 ~ /^runningboardd\[/ {
      if (tolower($0) ~ /termin|kill|jetsam|exit|reason|invalidat|memory|highwater|limit/) { print >> rb; fflush(rb) }
      next
    }
    $5 !~ /^\[bot\.ouro\.gatefold(:|\])/ || /text:/ { next }
    $5 == "[bot.ouro.gatefold:reader]" { print >> reader; fflush(reader) }
    /place (read|write)|place:|location |reflow|landing|landed|reopen|tapped|warm:|open:|first page|pages:|turn:|spread:|veil:|settle [0-9]|REPRO|snapshot:|back:/ \
      && !/\] visible|\] anchor[: ]/ { print >> place; fflush(place) }'
}

# The simulator's log stream, or the selftest's fake (CI_APP_LOG_STREAM).
stream() {
  if [ -n "${CI_APP_LOG_STREAM:-}" ]; then
    sh -c "$CI_APP_LOG_STREAM"
    return
  fi
  xcrun simctl spawn "$1" log stream --style compact --predicate \
    'subsystem == "bot.ouro.gatefold" OR (process == "runningboardd" AND eventMessage CONTAINS "bot.ouro.gatefold")'
}

# keep <udid> <dir>: streams until stopped. A stream that ends (its simulator not booted yet, shut down, or booted again
# by the tests) starts again every CI_APP_LOG_WAIT s (2), and its end goes into reader.log with its error, once for each
# new error or after lines came: in probe run 46463715090's shard 1 the simulator was shut down as the one stream began,
# and the shard kept no app log at all. CI_APP_LOG_STARTS caps the starts, for the selftest.
keep() {
  : >> "$2/place.log"; : >> "$2/rb.log"; : >> "$2/reader.log"
  starts=0
  noted=""
  while :; do
    starts=$((starts + 1))
    before="$(cat "$2/place.log" "$2/rb.log" "$2/reader.log" | wc -c)"
    stream "$1" 2> "$2/.app-log-stream.err" | split "$2"
    after="$(cat "$2/place.log" "$2/rb.log" "$2/reader.log" | wc -c)"
    why="$(tr '\n' ' ' < "$2/.app-log-stream.err" | cut -c1-300 | sed 's/ *$//')"
    why="${why:-no error}"
    if [ "$why" != "$noted" ] || [ "$after" != "$before" ]; then
      echo "$(date '+%Y-%m-%d %H:%M:%S.000') ci-app-log: the log stream ended ($why); started again every ${CI_APP_LOG_WAIT:-2} s (start $starts)" >> "$2/reader.log"
      noted="$why"
    fi
    if [ -n "${CI_APP_LOG_STARTS:-}" ] && [ "$starts" -ge "$CI_APP_LOG_STARTS" ]; then return 0; fi
    sleep "${CI_APP_LOG_WAIT:-2}"
  done
}

selftest() {
  dir="$(mktemp -d "${TMPDIR:-/tmp}/ci-app-log.XXXXXX")"
  split "$dir" <<'EOF'
2026-11-18 11:27:56.671 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] open: positions 12
2026-11-18 11:27:56.672 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] text: the words on the page
2026-11-18 11:27:56.673 Df Gatefold[16112:da4d] [bot.ouro.gatefold:place] place write chapter 3 at 0.42
2026-11-18 11:27:56.674 Df Gatefold[16112:da4d] [bot.ouro.gatefold:place] place: anchor text: words
2026-11-18 11:27:56.675 Df Gatefold[16112:da4d] [bot.ouro.gatefold:place] location ] visible 4
2026-11-18 11:27:56.676 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] main: held 9400 ms
2026-11-18 11:27:56.677 Df runningboardd[34:9a] [com.apple.runningboard:process] Terminating bot.ouro.gatefold: memory limit
2026-11-18 11:27:56.678 Df runningboardd[34:9a] [com.apple.runningboard:process] Acquiring assertion for bot.ouro.gatefold
2026-11-18 11:27:56.679 Df SpringBoard[20:1] [com.apple.SpringBoard:x] open: bot.ouro.gatefold place write
EOF
  want_reader="2026-11-18 11:27:56.671 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] open: positions 12
2026-11-18 11:27:56.676 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] main: held 9400 ms"
  want_place="2026-11-18 11:27:56.671 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] open: positions 12
2026-11-18 11:27:56.673 Df Gatefold[16112:da4d] [bot.ouro.gatefold:place] place write chapter 3 at 0.42"
  want_rb="2026-11-18 11:27:56.677 Df runningboardd[34:9a] [com.apple.runningboard:process] Terminating bot.ouro.gatefold: memory limit"
  fail=0
  [ "$(cat "$dir/reader.log")" = "$want_reader" ] || { echo "reader.log:"; cat "$dir/reader.log"; fail=1; }
  [ "$(cat "$dir/place.log")" = "$want_place" ] || { echo "place.log:"; cat "$dir/place.log"; fail=1; }
  [ "$(cat "$dir/rb.log")" = "$want_rb" ] || { echo "rb.log:"; cat "$dir/rb.log"; fail=1; }
  # A stream that ends starts again, and says so once in reader.log: in probe run 46463715090's shard 1 the simulator was
  # shut down as the stream began ("Unable to lookup in current state: Shutdown"), the stream ended at once, and the
  # shard's reader.log stayed empty while its tests ran. Here the first start fails twice the same way, then one
  # carries a line.
  keepdir="$(mktemp -d "${TMPDIR:-/tmp}/ci-app-log-keep.XXXXXX")"
  cat > "$keepdir/fake-stream.sh" <<'FAKE'
n=$(cat "$1/starts" 2> /dev/null || echo 0); n=$((n + 1)); echo "$n" > "$1/starts"
if [ "$n" -lt 3 ]; then echo "An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, code=405):" >&2; echo "Unable to lookup in current state: Shutdown" >&2; exit 149; fi
echo "2026-11-30 18:20:01.000 Df Gatefold[1:2] [bot.ouro.gatefold:reader] open: positions 12"
FAKE
  CI_APP_LOG_STREAM="sh $keepdir/fake-stream.sh $keepdir" CI_APP_LOG_STARTS=4 CI_APP_LOG_WAIT=0 keep none "$keepdir"
  if ! grep -q "open: positions 12" "$keepdir/reader.log"; then echo "keep: the line from the third start is not in reader.log"; fail=1; fi
  ended="$(grep -c "ci-app-log: the log stream ended (.*Unable to lookup in current state: Shutdown)" "$keepdir/reader.log")"
  [ "$ended" = 1 ] || { echo "keep: the same failure noted $ended times, not once:"; cat "$keepdir/reader.log"; fail=1; }
  [ "$fail" = 0 ] && echo "ci-app-log.sh selftest: ok"
  return "$fail"
}

case "${1:-}" in
  --selftest) selftest ;;
  --split) split "$2" ;;
  *)
    keep "$1" "$2"
    ;;
esac
