#!/bin/sh
# Keeps the app's logs as a shard runs, from one `log stream` in the simulator (gatefold#39, #76, #72):
#   ci-app-log.sh <udid> <dir>   run in the background; writes <dir>/place.log, rb.log and reader.log, and notes the
#                                stream's start, each death and restart, and its end, each with its time, in
#                                <dir>/app-log.err (simctl's own errors: <dir>/app-log.stream.err)
#   ci-app-log.sh --close <dir>  ends it: the stream stops without a restart, and the end is noted; a stream that
#                                won't end is killed, and that, or a keeper already gone without a note, is noted last
#   ci-app-log.sh --check <dir>  fails, naming the stream's last note, when <dir>/ui.log says tests ran and reader.log
#                                is empty: the stream gave nothing, the runner's fault (scripts/ci-retry.py's
#                                `log_empty` runs the shard once more); and fails, naming when, when a note says
#                                simctl answered "Bad or unknown session": CoreSimulator lost the device (`sim_lost`),
#                                unless that came after every test had passed and ended (a notice then)
#   ci-app-log.sh --split <dir>  the same split, of compact log lines on stdin
#   ci-app-log.sh --selftest
# Run 46871562341's ipad-place-rest (job 143426904527) passed 9 tests with all three logs empty: the stream gave nothing
# for 35 min, its errors went to /dev/null, nothing restarted it and nothing said so. A stream that dies now restarts,
# up to APP_LOG_RESTARTS times, the way a Real unfold place's does (scripts/log-stream.sh, shared), and an empty
# reader.log after tests ran is red, so proof that reads it can't pass on nothing.
# Each `log stream` is one more client the simulator's diagnosticd matches every message against, and the shards
# had three; on a 3-CPU runner diagnosticd was the busiest process in the test step after the app and its tests.
# One stream now carries all three and is split here:
#   place.log   the app's place lines (file and progression only)
#   rb.log      runningboardd's lines about the app: why the system ended it, if it did
#   reader.log  the reader's own lines (launch-jump landings among them), which ci-hang-sample.sh watches, and
#               WebKit's web process launches in the app: when each web view asked for a process, and when it was up
# Lines carrying the page's text are dropped from the app's two (runningboardd's carry none), and so are a
# multi-line message's later lines, which carry no subsystem to judge them by.
set -u

split() {
  dir="$1"
  : >> "$dir/place.log"; : >> "$dir/rb.log"; : >> "$dir/reader.log"
  : >> "$dir/webkit.log"
  awk -v place="$dir/place.log" -v rb="$dir/rb.log" -v reader="$dir/reader.log" -v webkit="$dir/webkit.log" '
    # Probe only (gatefold#94): WebKit'"'"'s loads, process assertions and view state, and runningboardd'"'"'s about its processes.
    $4 ~ /^runningboardd\[/ && /com\.apple\.WebKit/ { print >> webkit; fflush(webkit); next }
    $5 ~ /^\[com\.apple\.WebKit:/ { print >> webkit; fflush(webkit); if (!($4 ~ /^Gatefold\[/ && $5 == "[com.apple.WebKit:Process]")) next }
    $4 ~ /^runningboardd\[/ {
      if (tolower($0) ~ /termin|kill|jetsam|exit|reason|invalidat|memory|highwater|limit/) { print >> rb; fflush(rb) }
      next
    }
    # The first load in a web view waits on its web process: on CI the trace (gatefold#94) put 3.5-7.9 s there,
    # before the request reached the app. The WebKit process lines sit beside that wait in reader.log. They carry no
    # page text. The "delays launch" verdict comes with every web view and adds nothing to the line after it.
    $5 == "[com.apple.WebKit:Process]" {
      if (!/delaysWebProcessLaunchUntilFirstLoad/) { print >> reader; fflush(reader) }
      next
    }
    $5 !~ /^\[bot\.ouro\.gatefold(:|\])/ || /text:/ { next }
    $5 == "[bot.ouro.gatefold:reader]" { print >> reader; fflush(reader) }
    /place (read|write)|place:|location |reflow|landing|landed|reopen|tapped|warm:|open:|first page|pages:|turn:|spread:|veil:|settle [0-9]|REPRO|snapshot:|back:/ \
      && !/\] visible|\] anchor[: ]/ { print >> place; fflush(place) }'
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
2026-11-18 11:27:56.680 Df Gatefold[16112:da4d] [com.apple.WebKit:Process] 0x1 - PageConfiguration::delaysWebProcessLaunchUntilFirstLoad() -> false because of global default value
2026-11-18 11:27:56.681 Df Gatefold[16112:da4d] [com.apple.WebKit:Process] 0x2 - WebProcessPool::createWebPage: Not delaying WebProcess launch
2026-11-18 11:27:57.339 Df Gatefold[16112:da4d] [com.apple.WebKit:Process] 0x3 - [PID=16593] WebProcessProxy::didFinishLaunching:
2026-11-18 11:27:57.340 Df Gatefold[16112:da4d] [com.apple.WebKit:Loading] 0x4 - WebPageProxy::loadRequest: text: not a Process line
EOF
  want_reader="2026-11-18 11:27:56.671 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] open: positions 12
2026-11-18 11:27:56.676 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] main: held 9400 ms
2026-11-18 11:27:56.681 Df Gatefold[16112:da4d] [com.apple.WebKit:Process] 0x2 - WebProcessPool::createWebPage: Not delaying WebProcess launch
2026-11-18 11:27:57.339 Df Gatefold[16112:da4d] [com.apple.WebKit:Process] 0x3 - [PID=16593] WebProcessProxy::didFinishLaunching:"
  want_place="2026-11-18 11:27:56.671 Df Gatefold[16112:da4d] [bot.ouro.gatefold:reader] open: positions 12
2026-11-18 11:27:56.673 Df Gatefold[16112:da4d] [bot.ouro.gatefold:place] place write chapter 3 at 0.42"
  want_rb="2026-11-18 11:27:56.677 Df runningboardd[34:9a] [com.apple.runningboard:process] Terminating bot.ouro.gatefold: memory limit"
  fail=0
  [ "$(cat "$dir/reader.log")" = "$want_reader" ] || { echo "reader.log:"; cat "$dir/reader.log"; fail=1; }
  [ "$(cat "$dir/place.log")" = "$want_place" ] || { echo "place.log:"; cat "$dir/place.log"; fail=1; }
  [ "$(cat "$dir/rb.log")" = "$want_rb" ] || { echo "rb.log:"; cat "$dir/rb.log"; fail=1; }
  [ "$fail" = 0 ] && echo "ci-app-log.sh selftest: ok"
  return "$fail"
}

PREDICATE='subsystem == "bot.ouro.gatefold" OR (process == "runningboardd" AND eventMessage CONTAINS "bot.ouro.gatefold")
        OR (process == "Gatefold" AND subsystem == "com.apple.WebKit" AND category == "Process" AND eventMessage CONTAINS[c] "launch")
        OR (subsystem == "com.apple.WebKit" AND category IN {"ProcessSuspension", "Process", "Loading", "ViewState", "Network"}
            AND (process == "Gatefold" OR process BEGINSWITH "com.apple.WebKit"))
        OR (process == "runningboardd" AND eventMessage CONTAINS "com.apple.WebKit")'
APP_LOG_RESTARTS="${APP_LOG_RESTARTS:-3}"
APP_LOG_FIRST_LINE_WITHIN="${APP_LOG_FIRST_LINE_WITHIN:-180}"

# The stream, restarted when it dies, on stdout: a death the step's close didn't ask for is noted and restarted, at most
# APP_LOG_RESTARTS times. Each stream's pid is in <dir>/.app-log-stream.pid, for --close.
stream() {
  udid="$1" dir="$2" notes="$2/app-log.err" restarts=0
  # shellcheck source=scripts/log-stream.sh
  . "$(dirname "$0")/log-stream.sh"
  echo "$(date -u +%T) the app's log stream started" >> "$notes"
  log_stream_start "$udid" "$PREDICATE" /dev/stdout "$dir/app-log.stream.err" || true
  echo "$LOG_STREAM" > "$dir/.app-log-stream.pid"
  first_line_deadline "$dir"
  while :; do
    log_stream_wait
    if [ -e "$dir/.app-log-stop" ]; then
      echo "$(date -u +%T) the app's log stream closed with the step, after $restarts restarts" >> "$notes"
      return 0
    fi
    stuck=""
    [ ! -e "$dir/.app-log-stuck" ] || { stuck=yes; rm -f "$dir/.app-log-stuck"; }
    if [ "$restarts" -ge "$APP_LOG_RESTARTS" ]; then
      echo "$(date -u +%T) the app's log stream died ($(log_stream_how)) after $restarts restarts; no more" >> "$notes"
      return 0
    fi
    restarts=$((restarts + 1))
    # The restart's note says how it ended: for a stream the deadline ended, that it was stuck.
    [ -z "$stuck" ] || LOG_STREAM_HOW="stuck at its start: no line in $APP_LOG_FIRST_LINE_WITHIN s, so it was killed"
    log_stream_restart "$notes" || true
    echo "$LOG_STREAM" > "$dir/.app-log-stream.pid"
  done
}

# A stream stuck at its start: job 144026158352's simctl gave nothing and outlived every SIGTERM, so the shard's logs
# were lost and it ran again, about 60 Mac-min. The first line comes 38-114 s after the stream starts (316 shards'
# artifacts, 2026-12-02 12:00Z to 12-03 06:00Z: median 65, p99 86), while the build loads and the app launches. Once,
# APP_LOG_FIRST_LINE_WITHIN seconds after the start (180: the slowest plus about 60%), a stream that has given no line at
# all is marked stuck and killed (SIGKILL: SIGTERM didn't end it), and the loop above starts it again. One sleep, then
# one look: no polling. Apart from the pipe (stdout), so the split's awk isn't held open by it.
first_line_deadline() {
  dir="$1" stream_pid="$LOG_STREAM"
  (
    sleep "$APP_LOG_FIRST_LINE_WITHIN"
    [ ! -e "$dir/.app-log-stop" ] && [ ! -s "$dir/reader.log" ] && [ ! -s "$dir/place.log" ] && [ ! -s "$dir/rb.log" ] \
      && kill -0 "$stream_pid" 2>/dev/null || exit 0
    touch "$dir/.app-log-stuck"
    kill -KILL "$stream_pid" 2>/dev/null
  ) > /dev/null 2>&1 &
  echo $! > "$dir/.app-log-deadline.pid"
}

# Whether a pid runs: one that has died but isn't reaped yet still answers kill -0, and its state says so (Z).
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null && ! ps -o stat= -p "$1" 2>/dev/null | grep -q Z; }

# Waits, 0.1 s at a time and at most $2 tenths, for pid $1 to end.
await_end() {
  await_waited=0
  while alive "$1" && [ "$await_waited" -lt "$2" ]; do sleep 0.1; await_waited=$((await_waited + 1)); done
}

# Job 144026158352 (#959's verify run 47040124896, ipad-place-rest) passed 9 tests with reader.log empty: its simctl gave
# nothing and outlived this close's SIGTERM and the step's pkill, until the runner's orphan cleanup after the job. The
# script waited on it, so it noted nothing, and --check named only the stream's start. A stream that won't end is now
# killed and named, and so is a script found gone without a note; either note comes last, so --check names it.
close() {
  dir="$1"
  keeper="$(cat "$dir/.app-log.pid" 2>/dev/null)" stream="$(cat "$dir/.app-log-stream.pid" 2>/dev/null)"
  had_keeper=no; alive "$keeper" && had_keeper=yes
  touch "$dir/.app-log-stop"
  deadline="$(cat "$dir/.app-log-deadline.pid" 2>/dev/null)"
  [ -z "$deadline" ] || { pkill -P "$deadline" 2>/dev/null; kill "$deadline" 2>/dev/null; } || true
  kill "$stream" 2>/dev/null || true
  # The script notes the close as it ends; 5 s at most.
  await_end "$keeper" 50
  if alive "$stream"; then
    kill -KILL "$stream" 2>/dev/null || true
    await_end "$keeper" 20
    echo "$(date -u +%T) the app's log stream was stuck: simctl didn't end when closed, so it was killed" >> "$dir/app-log.err"
  elif [ "$had_keeper" = no ] && ! tail -1 "$dir/app-log.err" 2>/dev/null | grep -q 'no more$'; then
    echo "$(date -u +%T) the app's log stream and its keeper had ended without a note" >> "$dir/app-log.err"
  fi
  tail -1 "$dir/app-log.err" 2>/dev/null || true
}

check() {
  dir="$1"
  # In a variable: bash 3.2, macOS's sh, misreads the parentheses of a quoted sed script inside $( ).
  executed='s/.*Executed ([0-9]+) tests?, with .*/\1/p'
  failed='s/.*Executed [0-9]+ tests?, with ([0-9]+) failures?.*/\1/p'
  tests="$(sed -nE "$executed" "$dir/ui.log" 2>/dev/null | tail -1)"
  failures="$(sed -nE "$failed" "$dir/ui.log" 2>/dev/null | tail -1)"
  lines="$(grep -c "" "$dir/reader.log" 2>/dev/null || true)"
  echo "reader.log: ${lines:-0} lines; tests run: ${tests:-none}"
  # CoreSimulator lost the device: simctl answered "Bad or unknown session" for it (main's run 47094027092,
  # ipad-place-scroll-stalled, job 144215829933). If that came before the tests ended (ui.log's last line, xcodebuild's
  # end), or any test failed, nothing the shard reported can be trusted, its failures included: red, whatever the
  # tests did, and scripts/ci-retry.py's `sim_lost` runs the shard once more. Lost only after every test passed and
  # ended, at teardown or as the stream closed, the results stand: a notice, and no Mac spent on a retry for nothing.
  lost="$(grep -m1 'Bad or unknown session' "$dir/app-log.err" 2>/dev/null || true)"
  if [ -n "$lost" ]; then
    at="$(printf '%s\n' "$lost" | cut -c1-8)"
    device="$(printf '%s\n' "$lost" | sed -nE 's/.*com\.apple\.CoreSimulator\.SimDevice\.([0-9A-Fa-f-]+).*/\1/p')"
    ended="$(date -u -r "$dir/ui.log" +%T 2>/dev/null || true)"
    # Times of day (the notes carry no date): a loss more than 12 h before the end is taken as the next day's.
    after="$(printf '%s %s\n' "$at" "${ended:-}" | awk '{ split($1, a, ":"); split($2, e, ":")
      t = a[1] * 3600 + a[2] * 60 + a[3]; u = e[1] * 3600 + e[2] * 60 + e[3]; if (t < u - 43200) t += 86400
      print ($2 != "" && t > u) ? "yes" : "no" }')"
    if [ -n "$tests" ] && [ "$tests" -gt 0 ] && [ "${failures:-1}" = 0 ] && [ "$after" = yes ]; then
      echo "::notice::the simulator lost its device at $at, after its tests ended at $ended with all $tests passed, so they stand (scripts/ci-app-log.sh)"
    else
      echo "::error::the simulator lost its device at $at: CoreSimulator answered \"Bad or unknown session\" for ${device:-it} (scripts/ci-app-log.sh), so nothing this shard reported can be trusted"
      return 1
    fi
  fi
  [ -n "$tests" ] && [ "$tests" -gt 0 ] && [ "${lines:-0}" = 0 ] || return 0
  last="$(tail -1 "$dir/app-log.err" 2>/dev/null | sed -E 's/^[0-9]{2}:[0-9]{2}:[0-9]{2} //')"
  echo "::error::reader.log is empty though $tests tests ran: the app's log stream (scripts/ci-app-log.sh) gave nothing (${last:-no note})"
  return 1
}

case "${1:-}" in
  --selftest) selftest ;;
  --split) split "$2" ;;
  --close) close "$2" ;;
  --check) check "$2" ;;
  *)
    echo $$ > "$2/.app-log.pid"
    stream "$1" "$2" | split "$2"
    ;;
esac
