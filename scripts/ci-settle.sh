#!/bin/sh
# Holds a UI-test shard's first test until the runner's setup load has settled, read from the load sampler's log:
#   ci-settle.sh <load.log> <cap seconds>
#   bash scripts/test-ci-settle.sh     (its offline test)
# Setup leaves a 3-CPU runner far past its CPUs while the simulator's first-boot daemons run. In probe run 47462841499
# (ipad-taps-rest) the 1-minute load reached 742 at 01:49:51, with up to 829 runnable threads; in the log-stream A/B
# (run 47434591531) it was 300 to 446, and still 171 when the first test started. Tests that start in that storm are
# starved, and starved runners caused most of main's reds on 2026-12-04.
# This waits for two load.log samples in a row, taken after it began, with fewer runnable threads than twice the CPUs
# (the sample's `runnable N`: what waits for a CPU now; the 1-minute load trails it by minutes, so it is only logged
# beside it), and ends by <cap> whatever the count, so it never fails the job. In probe run 47462841499 it settled
# after 92 s. It says how long it waited and the sample it ended on, so each wait is measured; at the cap it writes a
# warning annotation. It reads each sample as ci-load-sample.sh writes it (every 20 s), looking every 5 s.
# CI_SETTLE_ON=simulator counts only the simulator's own runnable threads (the sample's `(simulator M)`): a warm seed
# (warm-sim.yml) waits for its device to quiet, under a bar of 2 (CI_SETTLE_CPUS=1), and the runner's own agent can hold
# 3 runnable threads alone (probe run 48001934090). A shard counts every runnable thread, as before.
# CI_SETTLE_CPUS and CI_SETTLE_POLL stand in for the CPU count and the 5 s in its test, and CI_SETTLE_SEEN for how many
# samples were in the log before it began, so its test can write every sample before it starts and sleep for none.
# Its time is perl's monotonic clock, in ms: counted in whole seconds (`date +%s`), a 1 s cap could end 0.1 s in, and any
# cap up to a second early (#1107's run 47695048038). The runners' `sh` (dash on Ubuntu, bash 3.2 on the Macs) has no
# $EPOCHREALTIME, and perl is on both.
set -u
log="$1"
cap="$2"
cpus="${CI_SETTLE_CPUS:-$(sysctl -n hw.ncpu)}"
poll="${CI_SETTLE_POLL:-5}"
bar=$((cpus * 2))
on="${CI_SETTLE_ON:-}"
what="runnable threads"
[ "$on" = simulator ] && what="of the simulator's runnable threads"
now_ms() { perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%d\n", clock_gettime(CLOCK_MONOTONIC) * 1000'; }
start="$(now_ms)"
seen="${CI_SETTLE_SEEN:-$(grep -c '^== [0-9]' "$log" 2>/dev/null)}" || seen=0
under=0
last="none"
while :; do
  elapsed=$(($(now_ms) - start))
  waited=$((elapsed / 1000))
  count="$(grep -c '^== [0-9]' "$log" 2>/dev/null)" || count=0
  if [ "$count" -gt "$seen" ]; then
    # Every sample after the ones already read, in order, as `at runnable load`: `== HH:MM:SS { 1m 5m 15m }`, then its
    # `cpu: ... runnable N (simulator M) ...` line. Each counts, however many landed since the last look: read only the
    # newest, two quiet samples in one look counted as one (#1169's run 47976743270). The newest without its cpu line
    # yet (`-`) is read again on the next look; an older one without it (`x`, its sampler cut short) counts for nothing.
    samples="$(awk -v from="$seen" -v on="$on" '
      /^== [0-9]/ { if (n > from && at != "") print at, (run == "" ? "x" : run), load; n++; at = $2; load = $4; run = "" }
      /^cpu: / {
        run = $0
        if (on == "simulator") { sub(/.*runnable [0-9]+ \(simulator /, "", run); sub(/\).*/, "", run) }
        else { sub(/.*runnable /, "", run); sub(/ .*/, "", run) }
      }
      END { if (n > from && at != "") print at, (run == "" ? "-" : run), load }' "$log")"
    while read -r at run load; do
      [ -n "$at" ] || continue
      [ "$run" = "-" ] && break
      seen=$((seen + 1))
      [ "$run" = "x" ] && continue
      last="$at $run $load"
      if [ "$run" -lt "$bar" ]; then under=$((under + 1)); else under=0; fi
      if [ "$under" -ge 2 ]; then
        echo "settled after ${waited} s: ${run} ${what}, under ${bar} (2 x ${cpus} CPUs) twice in a row; last sample ${last} (at, runnable, 1-minute load)"
        exit 0
      fi
    done <<SAMPLES
$samples
SAMPLES
  fi
  if [ "$elapsed" -ge $((cap * 1000)) ]; then
    echo "not settled by the cap, ${cap} s: last sample ${last} (at, runnable threads, 1-minute load); bar ${bar} runnable"
    echo "::warning title=Setup load never settled::The first test started at the settle cap (${cap} s) with the runner still past ${bar} runnable threads; last sample ${last} (at, runnable, 1-minute load). Its tests ran on a starved runner."
    exit 0
  fi
  sleep "$poll"
done
