#!/usr/bin/env bash
# Offline test of scripts/unfold-stream.sh, the app's log stream in a Real unfold place, with a fake xcrun whose log
# stream can be made to die as simctl's did: no simulator.
#   bash scripts/test-unfold-stream.sh
#
# Main's run 46657121020 at 141f5565 failed "Unfold at 0.83" (job 142687060666) "no unfold reached a spread (5 of 5
# begun)": `xcrun simctl spawn <udid> log stream` aborted at the first press (NSInternalInconsistencyException, "Invalid
# parameter not satisfying: devicePair", in CoreSimulator's -[SimDeviceSet addDevicePairAsync:]), so reader.log held
# only simctl's crash. The app had reached the spread (its screenshot shows two columns); nothing read it.
# shellcheck disable=SC2016 # each case's commands are single-quoted for the case's own eval
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
mkdir -p "$work/bin"
fails=0

# Fake xcrun. `simctl spawn <udid> log stream ...` prints the lines the "app" appends to $FAKE/app.log from its start on
# (a line written while no stream runs is lost, as the real one's are). It aborts as simctl did when $FAKE/die appears,
# and at its start when $FAKE/refuse exists. Each start is counted in $FAKE/starts. It says how far it has read in
# $FAKE/at, "<its pid> <bytes>", once it is reading and after each line it passes on: the test hands off by that, never
# by a sleep (gatefold#1067: on a slow runner a sleep let the app's lines outrun the stream, and the case failed). It
# looks at the app's log every $FAKE_POLL seconds: case 9 makes it slow, as a starved runner's would be.
cat > "$work/bin/xcrun" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "simctl spawn "*" log stream "*)
    echo x >> "$FAKE/starts"
    abort() {
      echo "*** Terminating app due to uncaught exception 'NSInternalInconsistencyException', reason: 'Invalid parameter not satisfying: devicePair'" >&2
      echo "libc++abi: terminating due to uncaught exception of type NSException" >&2
      kill -ABRT $$
    }
    [ ! -f "$FAKE/refuse" ] || abort
    touch "$FAKE/app.log"
    seen="$(wc -c < "$FAKE/app.log" | tr -d ' ')"
    at() { echo "$$ $seen" > "$FAKE/at.$$" && mv "$FAKE/at.$$" "$FAKE/at"; }
    at
    while :; do
      if [ -f "$FAKE/die" ]; then rm -f "$FAKE/die"; abort; fi
      size="$(wc -c < "$FAKE/app.log" | tr -d ' ')"
      if [ "$size" -gt "$seen" ]; then tail -c +"$((seen + 1))" "$FAKE/app.log" | head -c "$((size - seen))"; seen=$size; at; fi
      sleep "${FAKE_POLL:-0.05}"
    done ;;
  *) echo "fake xcrun: unexpected: $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$work/bin/xcrun"

expect() {  # expect CASE WHAT ACTUAL WANTED
  if [ "$3" = "$4" ]; then echo "ok   $1: $2"
  else echo "FAIL $1: $2: got [$3], wanted [$4]"; fails=$((fails + 1)); fi
}
count() { [ -f "$1" ] || { echo 0; return; }; grep -cF -- "$2" "$1" | tr -d ' '; }  # count FILE TEXT: lines holding it

# One case runs in a subshell of its own: the helper's state (the stream, its deaths) is the case's. CASE, then the
# commands; the place's files are in $work/CASE, and the output in $work/CASE/said.
run() {
  local name="$1"; shift
  mkdir -p "$work/$name/fake"
  : > "$work/$name/marks.log"
  # shellcheck disable=SC2034,SC2154,SC2329 # udid, stream and these functions are the helper's and the case's
  (
    export FAKE="$work/$name/fake" PATH="$work/bin:$PATH" STREAM_SETTLE=1 FAKE_POLL="${FAKE_POLL:-0.05}"
    out="$work/$name" udid=U-1
    # shellcheck source=/dev/null
    . "$here/unfold-stream.sh" || exit 99
    # until CONDITION...: waits for it, at most 30 s (a hang guard; nothing waits that long on a healthy run).
    until_() { local i; for i in $(seq 600); do "$@" && return 0; sleep 0.05; done; echo "until: gave up on $*"; return 1; }
    # The stream running now has read up to `$1` bytes of the app's log (0: has started reading).
    stream_read() { local pid bytes; read -r pid bytes < "$FAKE/at" 2>/dev/null || return 1; [ "$pid" = "$stream" ] && [ "$bytes" -ge "$1" ]; }
    # The app logs a line. While a stream runs, the line is written once that stream is reading, and the app goes on
    # once the stream has passed it on: a line is lost only when no stream runs, as the real one's are.
    say() {
      if stream_alive; then until_ eval 'stream_read 0 || ! stream_alive'; fi
      echo "2026-12-01 $*" >> "$FAKE/app.log"
      local size; size="$(wc -c < "$FAKE/app.log" | tr -d ' ')"
      if stream_alive; then until_ eval 'stream_read "$size" || ! stream_alive'; fi
    }
    redo_from_folded() { echo "folded" >> "$out/redone"; }
    # A round: its mark, the layout, the verdict. `die_in` NAME makes the stream die between the layout and the verdict.
    round() {
      echo "$1" >> "$out/ran"
      echo "UNFOLD $1" >> "$out/marks.log"
      say "layout spread $1"
      # The stream dies here, before the verdict: the round goes on once it has.
      if [ -f "$out/die-in-$1" ]; then rm -f "$out/die-in-$1"; touch "$FAKE/die"; until_ eval '! stream_alive'; fi
      say "reflow check $1: anchor-visible columns 2"
    }
    failing() { echo "UNFOLD $1" >> "$out/marks.log"; say "layout spread $1"; return 1; }
    "$@"
    echo "rc=$?" >> "$out/said"
    kill "$stream" 2>/dev/null || true
  ) >> "$work/$name/said" 2>&1
}
die_in() { touch "$work/$1/die-in-$2"; }

# 1. A healthy stream: every round's lines, once; nothing set aside, nothing redone.
mkdir -p "$work/healthy"
run healthy eval 'stream_start && unit round 1 && unit round 2 && unit round 3'
expect healthy "every unit ran" "$(count "$work/healthy/said" rc=0)" 1
expect healthy "each verdict once" "$(count "$work/healthy/reader.log" "reflow check")" 3
expect healthy "three marks" "$(grep -c "" "$work/healthy/marks.log")" 3
expect healthy "nothing set aside" "$(count "$work/healthy/reader.partial.log" "layout")" 0
expect healthy "no fault" "$([ -f "$work/healthy/stream.fault" ] && echo yes || echo no)" no
expect healthy "one stream" "$(grep -c "" "$work/healthy/fake/starts")" 1

# 2. 0.83 at 141f5565: the stream dies inside round 2. Its partial lines are set aside, its mark comes off, the stream
# restarts, the device is folded, and round 2 runs again whole: judged once, from a whole log.
mkdir -p "$work/once"
die_in once 2
run once eval 'stream_start && unit round 1 && unit round 2 && unit round 3'
expect once "the place goes on" "$(count "$work/once/said" rc=0)" 1
expect once "round 2's verdict, once" "$(count "$work/once/reader.log" "reflow check 2")" 1
expect once "round 2's layout, once (the partial one set aside)" "$(count "$work/once/reader.log" "layout spread 2")" 1
expect once "the partial round set aside" "$(count "$work/once/reader.partial.log" "layout spread 2")" 1
expect once "every verdict" "$(count "$work/once/reader.log" "reflow check")" 3
expect once "three marks, not four" "$(grep -c "" "$work/once/marks.log")" 3
expect once "folded before the redo" "$(grep -c "" "$work/once/redone" 2>/dev/null || echo 0)" 1
expect once "a second stream" "$(grep -c "" "$work/once/fake/starts")" 2
expect once "simctl's words stay out of reader.log" "$(count "$work/once/reader.log" "Terminating app")" 0
expect once "says so, with the crash's signature" \
  "$(count "$work/once/said" "::warning::the app's log stream died (simctl abort: Invalid parameter not satisfying: devicePair)")" 1
expect once "no fault" "$([ -f "$work/once/stream.fault" ] && echo yes || echo no)" no
expect once "the restart is noted, with its time (scripts/log-stream.sh)" \
  "$(grep -cE "^[0-9]{2}:[0-9]{2}:[0-9]{2} the app's log stream died \(simctl abort: Invalid parameter not satisfying: devicePair\); restarting$" "$work/once/stream.restarts" 2>/dev/null || echo 0)" 1

# 3. It dies again in the redone round: a runner fault, named with the signature, and the place ends there.
mkdir -p "$work/twice"
die_in twice 2
run twice eval 'stream_start && unit round 1 && unit eval "touch \"\$out/die-in-2\"; round 2" && unit round 3'
expect twice "the place ends" "$(count "$work/twice/said" rc=1)" 1
expect twice "the fault, named" "$(cat "$work/twice/stream.fault" 2>/dev/null)" \
  "the app's log stream died a second time (simctl abort: Invalid parameter not satisfying: devicePair)"
expect twice "round 3 never ran" "$(count "$work/twice/ran" "3")" 0
expect twice "round 2 ran twice" "$(count "$work/twice/ran" "2")" 2
expect twice "no partial verdict left in reader.log" "$(count "$work/twice/reader.log" "layout spread 2")" 0

# 4. A second death in a later round is a second death all the same: one restart per place.
mkdir -p "$work/later"
die_in later 1; die_in later 3
run later eval 'stream_start && unit round 1 && unit round 2 && unit round 3'
expect later "the place ends" "$(count "$work/later/said" rc=1)" 1
expect later "the fault, named" "$(count "$work/later/stream.fault" "the app's log stream died a second time (simctl abort: ")" 1
expect later "rounds 1 and 2 judged" "$(count "$work/later/reader.log" "reflow check")" 2

# 5. The stream won't restart: a runner fault.
mkdir -p "$work/norestart"
die_in norestart 1
run norestart eval 'stream_start && touch "$FAKE/refuse" && unit round 1'
expect norestart "the place ends" "$(count "$work/norestart/said" rc=1)" 1
expect norestart "the fault, named" "$(count "$work/norestart/stream.fault" "and didn't restart (simctl abort: Invalid parameter not satisfying: devicePair)")" 1

# 6. The stream doesn't start at all: stream_start fails, and the fault is named.
mkdir -p "$work/nostart/fake"; touch "$work/nostart/fake/refuse"
run nostart eval 'stream_start'
expect nostart "fails" "$(count "$work/nostart/said" rc=1)" 1
expect nostart "the fault, named" "$(cat "$work/nostart/stream.fault" 2>/dev/null)" \
  "the app's log stream died at its start (simctl abort: Invalid parameter not satisfying: devicePair)"

# 7. A unit that fails for its own reason, the stream alive: that failure stands, nothing is redone.
mkdir -p "$work/own"
run own eval 'stream_start && unit failing 1'
expect own "fails" "$(count "$work/own/said" rc=1)" 1
expect own "not redone" "$(grep -c "" "$work/own/fake/starts")" 1
expect own "no fault" "$([ -f "$work/own/stream.fault" ] && echo yes || echo no)" no

# 8. The place's step uses it: it sources the helper, starts the stream with it, and runs every launch, round, half
# open and early unfold as a unit, from folded when redone.
step="$here/../.github/workflows/real-unfold-place.yml"
expect wiring "sources the helper" "$(count "$step" 'source scripts/unfold-stream.sh')" 1
expect wiring "starts the stream with it" "$(count "$step" 'stream_start || streamless=1')" 1
expect wiring "no unfold when it didn't start" "$(count "$step" '[ "$streamless" = 1 ] || unfolds || true')" 1
expect wiring "no stream of its own" "$(count "$step" 'log stream --style compact')" 0
for u in "unit open_place" "unit unfold_round" "unit half_open" "unit early_unfold"; do
  expect wiring "$u" "$(count "$step" "$u ")" 1
done
expect wiring "a redo starts folded" "$(count "$step" 'redo_from_folded() {')" 1
# This test runs with the other scripts outside app.yml, and a change to the place's scripts unfolds on main, as a
# change to its workflow does (`changes`' reader step in app.yml).
expect wiring "this test runs in CI" "$(count "$here/../.github/workflows/actions.yml" 'run: bash scripts/test-unfold-stream.sh')" 1
reader="$(sed -nE "s/^ *if grep -E '(.*)' reader\.txt; then$/\1/p" "$here/../.github/workflows/app.yml")"
expect wiring "the place keeps its restarts" "$(count "$step" '${{ runner.temp }}/unfold/stream.restarts')" 1
expect wiring "the start and restart are the shared helper's" "$(count "$here/unfold-stream.sh" '. "$(dirname "${BASH_SOURCE[0]}")/log-stream.sh"')" 1
for f in scripts/unfold-stream.sh scripts/unfold-verdicts.sh scripts/log-stream.sh; do
  expect wiring "a change to $f unfolds" "$(echo "$f" | grep -cE "$reader" || true)" 1
done

# 9. Case 2 on a starved runner: the stream looks at the app's log every 0.6 s, not 0.05 s. The test waits on the
# stream, so its lines never outrun it. With the sleeps before gatefold#1067, this failed 5 times in 5.
mkdir -p "$work/slow"
die_in slow 2
FAKE_POLL=0.6 run slow eval 'stream_start && unit round 1 && unit round 2 && unit round 3'
expect slow "the place goes on" "$(count "$work/slow/said" rc=0)" 1
expect slow "round 2's verdict, once" "$(count "$work/slow/reader.log" "reflow check 2")" 1
expect slow "the partial round set aside" "$(count "$work/slow/reader.partial.log" "layout spread 2")" 1
expect slow "every verdict" "$(count "$work/slow/reader.log" "reflow check")" 3
expect slow "a second stream" "$(grep -c "" "$work/slow/fake/starts")" 2

# No hand-off gave up: each case waited on events, never past its guard.
expect harness "no hand-off ran out its guard" "$(cat "$work"/*/said | grep -c "until: gave up" || true)" 0

echo "$fails failed"
[ "$fails" = 0 ]
