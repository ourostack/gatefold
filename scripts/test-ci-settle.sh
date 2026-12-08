#!/usr/bin/env bash
# Offline test of scripts/ci-settle.sh against load.log files written as the sampler writes them: no runner.
#   bash scripts/test-ci-settle.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
fails=0
export CI_SETTLE_CPUS=3 CI_SETTLE_POLL=0.1

sample() { # sample <log> <HH:MM:SS> <1-minute load> <runnable>: one whole sample, as ci-load-sample.sh writes it
  printf '== %s { %s 300.00 200.00 }\nmemory: free 40%%\n 53.1 148752 DeviceHub\ncpu: host 126%%, simulator 31%% of 300%%; threads 2429, runnable %s (simulator 78), blocked 4\n' \
    "$2" "$3" "$4" >> "$1"
}
expect() { # expect <name> <output> <pattern>
  if printf '%s\n' "$2" | grep -qE "$3"; then echo "ok: $1"; else echo "FAIL: $1: wanted /$3/, got: $2"; fails=$((fails + 1)); fi
}

# 1. Samples taken before it began never count: two old quiet samples (CI_SETTLE_SEEN), then a busy one and two quiet
# ones, all written before it starts, so it reads them in one look. Each sample counts, not only the newest: written
# 0.3 s apart while it looked every 0.1 s, the two quiet ones once landed in one look on a slow runner and it counted
# one, so it waited out its 20 s cap (#1169's run 47976743270, job 147178114736).
log="$work/settles.log"
sample "$log" 01:40:00 10.00 2; sample "$log" 01:40:20 10.00 2
sample "$log" 01:41:00 742.00 829; sample "$log" 01:41:20 300.00 5; sample "$log" 01:41:40 85.44 4
out="$(CI_SETTLE_SEEN=2 sh "$here/ci-settle.sh" "$log" 20)"
expect "settles on two new samples under 2 x CPUs" "$out" "^settled after 0 s: 4 runnable threads, under 6 \(2 x 3 CPUs\) twice in a row; last sample 01:41:40 4 85.44"

# 2. A busy sample between quiet ones starts the count again, read in one look too.
log="$work/again.log"; : > "$log"
sample "$log" 01:41:00 50.00 5; sample "$log" 01:41:20 60.00 40; sample "$log" 01:41:40 50.00 3; sample "$log" 01:42:00 40.00 2
out="$(CI_SETTLE_SEEN=0 sh "$here/ci-settle.sh" "$log" 20)"
expect "a busy sample restarts the count" "$out" "^settled after 0 s: 2 runnable.*last sample 01:42:00 2 40.00"
log="$work/busy-last.log"; : > "$log"
sample "$log" 01:41:00 50.00 5; sample "$log" 01:41:20 50.00 4; sample "$log" 01:41:40 60.00 40
out="$(CI_SETTLE_SEEN=0 sh "$here/ci-settle.sh" "$log" 20)"
expect "two quiet samples settle it before a busy one after them" "$out" "^settled after 0 s: 4 runnable.*last sample 01:41:20 4 50.00"
# A sample cut short (no cpu line) with others after it counts for nothing and holds nothing up.
log="$work/cut.log"; : > "$log"
printf '== 01:41:00 { 50.00 40.00 30.00 }\nmemory: free 40%%\n' >> "$log"; sample "$log" 01:41:20 50.00 4; sample "$log" 01:41:40 50.00 3
out="$(CI_SETTLE_SEEN=0 sh "$here/ci-settle.sh" "$log" 20)"
expect "a sample cut short before later ones is passed over" "$out" "^settled after 0 s: 3 runnable.*last sample 01:41:40 3 50.00"

# 3. A sample whose cpu line isn't written yet is read again, not taken as 0 runnable or an error. Both samples are
# there before it starts, and the cpu line comes 0.5 s later: a look before it waits, one after it settles.
log="$work/partial.log"; : > "$log"
sample "$log" 01:41:00 50.00 4; printf '== 01:41:20 { 50.00 40.00 30.00 }\nmemory: free 40%%\n' >> "$log"
( sleep 0.5; printf 'cpu: host 1%%, simulator 1%% of 300%%; threads 9, runnable 3 (simulator 1), blocked 0\n' >> "$log" ) &
out="$(CI_SETTLE_SEEN=0 sh "$here/ci-settle.sh" "$log" 20 2>&1)"; wait
expect "a half-written sample waits for its cpu line" "$out" "^settled after [0-9]+ s: 3 runnable threads.*last sample 01:41:20 3 50.00"
if printf '%s\n' "$out" | grep -q "expression"; then echo "FAIL: a half-written sample made a shell error: $out"; fails=$((fails + 1)); else echo "ok: a half-written sample makes no shell error"; fi

# 4. A runner that never settles ends at the cap, with a warning annotation and exit 0.
# Its busy samples come every 0.3 s until it has ended.
log="$work/never.log"; : > "$log"
( t=0; while [ ! -e "$work/never.done" ] && [ "$t" -lt 60 ]; do
    sleep 0.3; t=$((t + 1)); sample "$log" "$(printf '01:41:%02d' "$t")" 400.00 300
  done ) &
# Begun only once the writer has written its first sample, so the case tests the cap, not the writer's start-up: begun
# 0.3 s before that sample, one local run under load read none within the 1 s cap ("last sample none").
w=0; until grep -q '^cpu: ' "$log" || [ "$w" -ge 600 ]; do sleep 0.05; w=$((w + 1)); done
if [ "$w" -ge 600 ]; then echo "FAIL: the never-settling writer wrote no sample within 30 s; its log: $(cat "$log")"; fails=$((fails + 1)); fi
out="$(sh "$here/ci-settle.sh" "$log" 1)"; code=$?; touch "$work/never.done"; wait
expect "the cap ends it" "$out" "^not settled by the cap, 1 s: last sample 01:41:[0-9]{2} 300 400.00"
expect "the cap writes a warning annotation" "$out" "^::warning title=Setup load never settled::"
[ "$code" = 0 ] && echo "ok: the cap never fails the job" || { echo "FAIL: exit $code at the cap"; fails=$((fails + 1)); }

# 5. No load.log at all (the sampler never started) ends at the cap too, never an error.
out="$(sh "$here/ci-settle.sh" "$work/missing.log" 1 2>&1)"; code=$?
expect "no log ends at the cap" "$out" "^not settled by the cap, 1 s: last sample none"
[ "$code" = 0 ] && echo "ok: no log never fails the job" || { echo "FAIL: exit $code with no log"; fails=$((fails + 1)); }

# 6. The cap is at least its seconds, never less: counted in whole seconds, a 1 s cap ended 0.1 s in, before any sample
# (#1107's run 47695048038). Five runs, each starting wherever in a second it happens to, looking every 20 ms.
ms() { perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%d\n", clock_gettime(CLOCK_MONOTONIC) * 1000'; }
shortest=""
for _ in 1 2 3 4 5; do
  began="$(ms)"; CI_SETTLE_POLL=0.02 sh "$here/ci-settle.sh" "$work/missing.log" 1 > /dev/null 2>&1; took=$(($(ms) - began))
  [ -n "$shortest" ] && [ "$shortest" -le "$took" ] || shortest="$took"
done
if [ "$shortest" -ge 1000 ]; then echo "ok: a 1 s cap waits at least 1 s (shortest of 5: $shortest ms)"
else echo "FAIL: a 1 s cap ended after $shortest ms"; fails=$((fails + 1)); fi

# 7. A warm seed (warm-sim.yml) waits on the simulator's own runnable threads only (CI_SETTLE_ON=simulator), under a
# bar of 2 (CI_SETTLE_CPUS=1): the runner's own agent held 3 runnable threads alone (probe run 48001934090), so a bar
# of 2 on the whole count might never be met by a quiet simulator.
sample_sim() { # sample_sim <log> <HH:MM:SS> <runnable> <the simulator's runnable>
  printf '== %s { 9.00 9.00 9.00 }\ncpu: host 90%%, simulator 10%% of 300%%; threads 2000, runnable %s (simulator %s), blocked 0\n' \
    "$2" "$3" "$4" >> "$1"
}
log="$work/seed.log"; : > "$log"
sample_sim "$log" 02:00:00 9 7; sample_sim "$log" 02:00:20 5 1; sample_sim "$log" 02:00:40 4 0
out="$(CI_SETTLE_ON=simulator CI_SETTLE_CPUS=1 CI_SETTLE_SEEN=0 sh "$here/ci-settle.sh" "$log" 20)"
expect "a seed settles on the simulator's own threads" "$out" \
  "^settled after 0 s: 0 of the simulator's runnable threads, under 2 \(2 x 1 CPUs\) twice in a row; last sample 02:00:40 0 9.00"
out="$(CI_SETTLE_CPUS=1 CI_SETTLE_SEEN=0 sh "$here/ci-settle.sh" "$log" 1)"
expect "without it, a shard still waits on the whole count" "$out" "^not settled by the cap, 1 s: last sample 02:00:40 4 9.00"

[ "$fails" = 0 ] && echo "ci-settle: all passed" || { echo "ci-settle: $fails failed"; exit 1; }
