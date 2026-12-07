#!/usr/bin/env bash
# Offline test of scripts/ci-app-log.sh, a UI test shard's app log stream, with a fake xcrun whose log stream can stay
# silent, die as simctl's did, or refuse to start: no simulator.
#   bash scripts/test-ci-app-log.sh
#
# Run 46871562341's ipad-place-rest (job 143426904527) passed its 9 tests with place.log, rb.log and reader.log all
# empty: the stream gave nothing for 35 min and nothing said so. Its stderr went to /dev/null and it was never
# restarted. Now a stream that dies restarts (scripts/log-stream.sh, as a Real unfold place's does), each start, death
# and restart is noted with its time in app-log.err, and a reader.log still empty after tests ran is the runner's fault.
# shellcheck disable=SC2016 # each case's commands are single-quoted for the case's own eval
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
mkdir -p "$work/bin"
fails=0

# Fake xcrun. `simctl spawn <udid> log stream ...` prints the lines the "app" appends to $FAKE/app.log from its start on.
# It aborts as simctl did when $FAKE/die appears, at its start while $FAKE/refuse exists, and prints nothing (but runs)
# while $FAKE/silent exists. With $FAKE/stuck at its start it ignores SIGTERM, as job 144026158352's simctl did; with
# $FAKE/stuck-once, only this start does, and it prints nothing (the file goes). Each start is counted in $FAKE/starts,
# and each stream that has begun reading in $FAKE/reading; $FAKE/at holds the bytes of the app's log it has read, printed
# or not. The cases wait on these and on what ci-app-log.sh writes, never on a sleep: on a busy runner a fixed 0.8 s
# wasn't long enough for a restart (#1104's merge run 47689787022, case 3).
cat > "$work/bin/xcrun" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "simctl spawn "*" log stream "*)
    echo x >> "$FAKE/starts"
    [ ! -f "$FAKE/stuck" ] || trap '' TERM
    mute=no
    if [ -f "$FAKE/stuck-once" ]; then rm -f "$FAKE/stuck-once"; trap '' TERM; mute=yes; fi
    abort() {
      echo "*** Terminating app due to uncaught exception 'NSInternalInconsistencyException', reason: 'Invalid parameter not satisfying: devicePair'" >&2
      kill -ABRT $$
    }
    [ ! -f "$FAKE/refuse" ] || abort
    touch "$FAKE/app.log"
    seen="$(wc -c < "$FAKE/app.log" | tr -d ' ')"
    at() { echo "$seen" > "$FAKE/at.$$" && mv "$FAKE/at.$$" "$FAKE/at"; }
    at; echo x >> "$FAKE/reading"
    while :; do
      if [ -f "$FAKE/die" ]; then rm -f "$FAKE/die"; abort; fi
      size="$(wc -c < "$FAKE/app.log" | tr -d ' ')"
      if [ ! -f "$FAKE/silent" ] && [ "$mute" = no ] && [ "$size" -gt "$seen" ]; then
        tail -c +"$((seen + 1))" "$FAKE/app.log" | head -c "$((size - seen))"
      fi
      [ "$size" = "$seen" ] || { seen=$size; at; }
      sleep 0.05
    done ;;
  *) echo "fake xcrun: unexpected: $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$work/bin/xcrun"

expect() {  # expect CASE WHAT ACTUAL WANTED
  if [ "$3" = "$4" ]; then echo "ok   $1: $2"
  else echo "FAIL $1: $2: got [$3], wanted [$4]"; fails=$((fails + 1)); fi
}
count() { [ -f "$1" ] || { echo 0; return; }; grep -cE -- "$2" "$1" | tr -d ' '; }  # count FILE REGEX: lines matching
lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
# What a case's stream and keeper have done so far, for a wait that ran out.
seen() {
  printf 'starts %s, streams reading %s, read %s of %s bytes, reader.log %s lines, notes [%s]' \
    "$(lines "$work/$1/fake/starts")" "$(lines "$work/$1/fake/reading")" "$(cat "$work/$1/fake/at" 2>/dev/null || echo none)" \
    "$(wc -c < "$work/$1/fake/app.log" 2>/dev/null | tr -d ' ')" "$(lines "$work/$1/reader.log")" \
    "$(sed 's/^[0-9:]* //' "$work/$1/app-log.err" 2>/dev/null | tr '\n' ';')"
}
# until_ CASE WHAT CONDITION: waits for CONDITION (eval'd), looking every 0.05 s, at most 30 s, a hang guard: nothing
# healthy takes that long. At the limit the case fails, saying what it waited for and what it saw.
until_() {
  local name="$1" what="$2"
  for _ in $(seq 600); do eval "$3" && return 0; sleep 0.05; done
  echo "FAIL $name: waited 30 s for $what; saw $(seen "$name")"; fails=$((fails + 1)); return 1
}

# restarted CASE PID: the keeper has restarted the stream that was PID, and the new one is reading. The keeper records
# the new stream's pid only once the restart has settled, so a close after this finds it back in its loop.
restarted() {
  # shellcheck disable=SC2034 # read by the condition, eval'd inside until_
  local was="$2"
  until_ "$1" "the stream's restart" \
    '[ "$(lines "$work/$1/fake/reading")" -ge 2 ] && [ "$(cat "$work/$1/.app-log-stream.pid" 2>/dev/null)" != "$was" ]'
}
# The app logs a reader line and a runningboardd line, as the shard's tests make it, and goes on once both are split
# into their logs (or, from a silent stream, once it has read them).
say() {
  local page="$2"  # the conditions below are eval'd inside until_, where $2 is its own
  printf '%s\n' "2026-12-02 11:43:2$2.000 Df Gatefold[9302:932a] [bot.ouro.gatefold:reader] open: page $2" \
    "2026-12-02 11:43:2$2.001 Df runningboardd[34:9a] [com.apple.runningboard:process] Terminating bot.ouro.gatefold: exit" \
    >> "$work/$1/fake/app.log"
  if [ -f "$work/$1/fake/silent" ]; then
    until_ "$1" "the stream to read page $page" \
      '[ "$(cat "$work/$1/fake/at" 2>/dev/null || echo 0)" -ge "$(wc -c < "$work/$1/fake/app.log" | tr -d " ")" ]'
  else
    until_ "$1" "page $page in reader.log and rb.log" \
      '[ "$(count "$work/$1/reader.log" "open: page $page$")" -ge 1 ] && [ "$(count "$work/$1/rb.log" "11:43:2$page\.001")" -ge 1 ]'
  fi
}
# A shard: its folder, the stream started as ui-tests.yml starts it, then the case's steps, then the close.
begin() {
  mkdir -p "$work/$1/fake"
  (cd "$work/$1" && FAKE="$work/$1/fake" PATH="$work/bin:$PATH" LOG_STREAM_SETTLE=0.3 \
    APP_LOG_FIRST_LINE_WITHIN="${FIRST_LINE_WITHIN:-180}" \
    nohup sh "$here/ci-app-log.sh" U-1 "$work/$1" > /dev/null 2>&1 &) 2> /dev/null  # with the subshell's job notices
  until_ "$1" "the keeper and its stream reading" \
    '[ -s "$work/$1/.app-log.pid" ] && [ -s "$work/$1/.app-log-stream.pid" ] && [ "$(lines "$work/$1/fake/reading")" -ge 1 ]'
}
close() { FAKE="$work/$1/fake" sh "$here/ci-app-log.sh" --close "$work/$1" > "$work/$1/closed" 2>&1; }
check() {  # check NAME TESTS: ui.log says TESTS ran (or none, if empty), then --check; its output in said, code in code
  [ -z "$2" ] || printf '\t Executed %s tests, with 0 failures (0 unexpected) in 1880.881 (1880.914) seconds\n' "$2" > "$work/$1/ui.log"
  sh "$here/ci-app-log.sh" --check "$work/$1" > "$work/$1/said" 2>&1
  echo $? > "$work/$1/code"
}
note() { count "$work/$1/app-log.err" "^[0-9]{2}:[0-9]{2}:[0-9]{2} $2"; }

# 1. A healthy stream: the app's lines split as before, a start and a close noted, and the check passes.
begin healthy
say healthy 1; say healthy 2
close healthy
check healthy 9
expect healthy "reader lines" "$(count "$work/healthy/reader.log" 'open: page')" 2
expect healthy "runningboardd lines" "$(count "$work/healthy/rb.log" 'Terminating')" 2
expect healthy "one stream" "$(grep -c "" "$work/healthy/fake/starts")" 1
expect healthy "its start noted" "$(note healthy "the app's log stream started$")" 1
expect healthy "its close noted" "$(note healthy "the app's log stream closed with the step, after 0 restarts$")" 1
expect healthy "the check passes" "$(cat "$work/healthy/code")" 0
expect healthy "and says what it read" "$(count "$work/healthy/said" '^reader.log: 2 lines; tests run: 9$')" 1
expect healthy "the stream is gone after the close" "$(kill -0 "$(cat "$work/healthy/.app-log-stream.pid")" 2>/dev/null && echo running || echo gone)" gone
expect healthy "and so is the script" "$(kill -0 "$(cat "$work/healthy/.app-log.pid")" 2>/dev/null && echo running || echo gone)" gone

# 2. Job 143426904527's shape: the stream ran the whole time and gave nothing, and 9 tests ran. Red, the runner's, and
# app-log.err says the stream never died.
begin silent
touch "$work/silent/fake/silent"
say silent 1; say silent 2
close silent
check silent 9
expect silent "reader.log empty" "$(grep -c "" "$work/silent/reader.log")" 0
expect silent "the check fails" "$(cat "$work/silent/code")" 1
expect silent "names it, with the stream's own record" \
  "$(count "$work/silent/said" "^::error::reader.log is empty though 9 tests ran: the app's log stream \(scripts/ci-app-log.sh\) gave nothing \(the app's log stream closed with the step, after 0 restarts\)$")" 1

# 3. The stream dies as simctl's did: it restarts, the death and restart are noted with their time and simctl's
# words, and the app's lines after it are kept.
begin dies
say dies 1
first="$(cat "$work/dies/.app-log-stream.pid")"
touch "$work/dies/fake/die"
restarted dies "$first"
say dies 2
close dies
check dies 9
expect dies "a second stream" "$(grep -c "" "$work/dies/fake/starts")" 2
expect dies "the death and restart noted" \
  "$(note dies "the app's log stream died \(simctl abort: Invalid parameter not satisfying: devicePair\); restarting$")" 1
expect dies "the lines after it kept" "$(count "$work/dies/reader.log" 'open: page 2')" 1
expect dies "its close counts the restart" "$(note dies "the app's log stream closed with the step, after 1 restarts$")" 1
expect dies "the check passes" "$(cat "$work/dies/code")" 0

# 4. A stream that won't come back stops after APP_LOG_RESTARTS (3) restarts, and says so; with no line read, the
# check names the last word.
begin refuses
touch "$work/refuses/fake/refuse" "$work/refuses/fake/die"
until_ refuses "the keeper giving up" '[ "$(count "$work/refuses/app-log.err" "after 3 restarts; no more$")" -ge 1 ]'
close refuses
check refuses 4
expect refuses "four starts, then no more" "$(grep -c "" "$work/refuses/fake/starts")" 4
expect refuses "gave up, noted" "$(note refuses "the app's log stream died \(simctl abort: Invalid parameter not satisfying: devicePair\) after 3 restarts; no more$")" 1
expect refuses "red, with that word" \
  "$(count "$work/refuses/said" "^::error::reader.log is empty though 4 tests ran: .* gave nothing \(the app's log stream died \(simctl abort: .*\) after 3 restarts; no more\)$")" 1

# 5. Job 144026158352's shape (#959's verify run 47040124896, ipad-place-rest): the stream gave nothing, and its simctl
# didn't end at the close's SIGTERM, nor at the step's pkill; only the runner's orphan cleanup ended it, after the job.
# The keeper waited on it the whole time, so it noted nothing, and the check named only the stream's start. Now the
# close kills a stream that won't end, and the check names that.
mkdir -p "$work/stuck/fake"; touch "$work/stuck/fake/silent" "$work/stuck/fake/stuck"
begin stuck
say stuck 1
close stuck
check stuck 9
expect stuck "the stream is gone after the close" "$(kill -0 "$(cat "$work/stuck/.app-log-stream.pid")" 2>/dev/null && echo running || echo gone)" gone
expect stuck "and so is the script" "$(kill -0 "$(cat "$work/stuck/.app-log.pid")" 2>/dev/null && echo running || echo gone)" gone
expect stuck "noted, last" "$(tail -1 "$work/stuck/app-log.err" | grep -cE "^[0-9:]{8} the app's log stream was stuck: simctl didn't end when closed, so it was killed$" | tr -d ' ')" 1
expect stuck "the check names it" \
  "$(count "$work/stuck/said" "^::error::reader.log is empty though 9 tests ran: the app's log stream \(scripts/ci-app-log.sh\) gave nothing \(the app's log stream was stuck: simctl didn't end when closed, so it was killed\)$")" 1

# 6. The same stream, stuck at its start, is caught early: a stream that has given no line APP_LOG_FIRST_LINE_WITHIN
# seconds after it started is killed and started again, as a death is, so the shard keeps its logs and isn't run
# again (job 144026158352's rerun took about 60 Mac-min).
mkdir -p "$work/early/fake"; touch "$work/early/fake/stuck-once"
FIRST_LINE_WITHIN=1 begin early
restarted early "$(cat "$work/early/.app-log-stream.pid")"
say early 1; say early 2
close early
check early 9
expect early "a second stream" "$(grep -c "" "$work/early/fake/starts")" 2
expect early "the first noted as stuck at its start" \
  "$(note early "the app's log stream died \(stuck at its start: no line in 1 s, so it was killed\); restarting$")" 1
expect early "the app's lines after it kept" "$(count "$work/early/reader.log" 'open: page')" 2
expect early "its close counts the restart" "$(note early "the app's log stream closed with the step, after 1 restarts$")" 1
expect early "the check passes: the shard isn't run again" "$(cat "$work/early/code")" 0
expect early "no stream left" "$(pgrep -f "$work/early/fake" > /dev/null && echo running || echo gone)" gone
# A stream that gave its first line in time is left alone.
expect healthy "not counted as stuck" "$(note healthy "stuck at its start")" 0

# 7. The keeper (ci-app-log.sh itself) is gone before the close, with its stream, and noted nothing: the close says so.
begin orphaned
say orphaned 1
keeper="$(cat "$work/orphaned/.app-log.pid")" orphan="$(cat "$work/orphaned/.app-log-stream.pid")"
{ pkill -KILL -P "$keeper"; kill -KILL "$keeper" "$orphan"; } 2>/dev/null
until_ orphaned "the keeper and its stream gone" '! kill -0 "$keeper" 2>/dev/null && ! kill -0 "$orphan" 2>/dev/null'
close orphaned
expect orphaned "noted, last" "$(tail -1 "$work/orphaned/app-log.err" | grep -cE "^[0-9:]{8} the app's log stream and its keeper had ended without a note$" | tr -d ' ')" 1
expect healthy "a close that went as planned notes no such thing" "$(note healthy "the app's log stream (was stuck|and its keeper)")" 0

# 8. No test ran (or ui.log says nothing): an empty reader.log isn't this check's to judge.
mkdir -p "$work/notests"
: > "$work/notests/reader.log"
check notests 0
expect notests "0 tests: passes" "$(cat "$work/notests/code")" 0
rm -f "$work/notests/ui.log"
check notests ""
expect notests "no ui.log: passes" "$(cat "$work/notests/code")" 0

# 10. Job 144215829933's shape (main's run 47094027092, ipad-place-scroll-stalled): CoreSimulator lost the device under
# the shard. Its tests ran (3, and 2 failed), reader.log has lines, and the stream died and restarted until simctl
# answered "Bad or unknown session" for the device. Nothing the shard reported can be trusted then, its failures
# included: the check is red and names it, from the first note that says so, whatever the tests did.
mkdir -p "$work/lost"
printf 'open: page 1\n' > "$work/lost/reader.log"
# ui.log as xcodebuild left it: 3 tests, 2 failed, its last line written at 12:41:31 (UTC), when the tests ended.
ran() {  # ran CASE TESTS FAILURES HHMM.SS: ui.log says so, last written at that time of 2026-12-03, UTC
  printf '\t Executed %s tests, with %s failures (0 unexpected) in 1880.881 (1880.914) seconds\n' "$2" "$3" > "$work/$1/ui.log"
  TZ=UTC touch -t "20261203$4" "$work/$1/ui.log"
}
ran lost 3 2 1241.31
printf '%s\n' "11:58:40 the app's log stream started" \
  "12:42:58 the app's log stream died (simctl signal 21: $(printf '\t')Bad or unknown session: com.apple.CoreSimulator.SimDevice.E0F7045D-4422-4022-AB1F-53DE03C586BA); restarting" \
  "12:43:11 the app's log stream died (simctl signal 21: $(printf '\t')Bad or unknown session: com.apple.CoreSimulator.SimDevice.E0F7045D-4422-4022-AB1F-53DE03C586BA) after 3 restarts; no more" \
  > "$work/lost/app-log.err"
check lost ""
expect lost "the check fails" "$(cat "$work/lost/code")" 1
expect lost "names the lost device, from the first note that says so" \
  "$(count "$work/lost/said" '^::error::the simulator lost its device at 12:42:58: CoreSimulator answered "Bad or unknown session" for E0F7045D-4422-4022-AB1F-53DE03C586BA \(scripts/ci-app-log\.sh\), so nothing this shard reported can be trusted$')" 1
expect lost "once" "$(count "$work/lost/said" '^::error::')" 1
# The same, with no test run: still red, still named (a device lost before any test ran is the runner's too).
mkdir -p "$work/lostearly"
: > "$work/lostearly/reader.log"
sed -n 3p "$work/lost/app-log.err" > "$work/lostearly/app-log.err"
check lostearly ""
expect lostearly "the check fails" "$(cat "$work/lostearly/code")" 1
expect lostearly "and names it" "$(count "$work/lostearly/said" '^::error::the simulator lost its device at 12:43:11: ')" 1
# Lost before the last test ended, though every test passed: red too, since the passes came from a device going away.
mkdir -p "$work/lostmid"
cp "$work/lost/reader.log" "$work/lost/app-log.err" "$work/lostmid/"
ran lostmid 3 0 1244.00
check lostmid ""
expect lostmid "the check fails" "$(cat "$work/lostmid/code")" 1
expect lostmid "and names it" "$(count "$work/lostmid/said" '^::error::the simulator lost its device at 12:42:58: ')" 1
# Lost only at teardown: every test passed and had ended (ui.log's last line, 12:41:31) before the first note of the lost
# device (12:42:58), so the results stand. The check passes and says so, and no Mac is spent on a retry for nothing.
mkdir -p "$work/teardown"
cp "$work/lost/reader.log" "$work/lost/app-log.err" "$work/teardown/"
ran teardown 3 0 1241.31
check teardown ""
expect teardown "the check passes" "$(cat "$work/teardown/code")" 0
expect teardown "no error" "$(count "$work/teardown/said" '^::error::')" 0
expect teardown "says the loss came after its tests, which stand" \
  "$(count "$work/teardown/said" '^::notice::the simulator lost its device at 12:42:58, after its tests ended at 12:41:31 with all 3 passed, so they stand \(scripts/ci-app-log\.sh\)$')" 1
# A stream that died another way and came back isn't this.
expect dies "a stream that died another way: no lost device" "$(count "$work/dies/said" 'lost its device')" 0

# 9. The shard uses it: the close goes through --close before the stream is killed, then --check; app-log.err is
# uploaded; the stream comes from the shared helper; this test runs in CI.
wf="$here/../.github/workflows/ui-tests.yml"
close_step="$(awk '/- name: The app.s place log, closed off/ { on = 1; next } on && /^      - / { exit } on' "$wf")"
expect wiring "closes through ci-app-log.sh first" "$(printf '%s\n' "$close_step" | grep -n 'ci-app-log.sh --close\|pkill -f "log stream' | head -1 | grep -c -- '--close' | tr -d ' ')" 1
expect wiring "checks last" "$(printf '%s\n' "$close_step" | grep -v '^ *#' | grep -v '^ *$' | tail -1 | grep -c 'sh scripts/ci-app-log.sh --check "$RUNNER_TEMP"' | tr -d ' ')" 1
expect wiring "uploads app-log.err" "$(grep -c '${{ runner.temp }}/app-log.err$' "$wf" | tr -d ' ')" 1
expect wiring "and the stream's own errors" "$(grep -c '${{ runner.temp }}/app-log.stream.err$' "$wf" | tr -d ' ')" 1
expect wiring "the shared start" "$(grep -c 'log_stream_start ' "$here/ci-app-log.sh" | tr -d ' ')" 1
expect wiring "the shared restart" "$(grep -c 'log_stream_restart ' "$here/ci-app-log.sh" | tr -d ' ')" 1
expect wiring "no stream of its own" "$(grep -c 'simctl spawn' "$here/ci-app-log.sh" | tr -d ' ')" 0
expect wiring "this test runs in CI" "$(grep -c 'bash scripts/test-ci-app-log.sh' "$here/../.github/workflows/app.yml" | tr -d ' ')" 1

pkill -f "$work/" 2>/dev/null || true; pkill -KILL -f "$work/" 2>/dev/null || true
echo "$fails failed"
[ "$fails" = 0 ]
