#!/bin/sh
# Holds the first test until the runner's setup load has settled (probe), read from the load sampler's own log:
#   ci-settle.sh <load.log> <cap seconds>
# Setup leaves the runner far past its CPUs: in the log-stream A/B (run 47434591531, ipad-taps-rest) the 1-minute
# load was 300 to 446 between 22:05 and 22:12, as the simulator's first-boot daemons ran (amsaccountsd, assistantd,
# itunescloudd, suggestd), and still 171 when the first test started at 22:14. This waits for two load.log samples in a
# row, taken after it began, with fewer runnable threads than twice the CPUs (the sample's `runnable N`: what is
# waiting for a CPU now; the 1-minute load trails it by minutes, so it is only logged beside it), and ends by <cap>
# whatever the count. It says how long it waited and the sample it ended on, so the wait itself is measured. No fixed
# sleep: it reads each new sample as ci-load-sample.sh writes it (every 20 s).
set -u
log="$1"
cap="$2"
cpus="$(sysctl -n hw.ncpu)"
bar=$((cpus * 2))
start="$(date +%s)"
seen="$(grep -c '^== [0-9]' "$log" 2>/dev/null || echo 0)"
under=0
last="none"
while :; do
  now="$(date +%s)"
  waited=$((now - start))
  count="$(grep -c '^== [0-9]' "$log" 2>/dev/null || echo 0)"
  if [ "$count" -gt "$seen" ]; then
    seen="$count"
    # `== HH:MM:SS { 1m 5m 15m }`, then its `cpu: ... runnable N (simulator M) ...` line; a sample counts once its
    # cpu line is written.
    last="$(awk '/^== [0-9]/ { at = $2; load = $4; run = "" } /^cpu: / { run = $0; sub(/.*runnable /, "", run); sub(/ .*/, "", run) } END { print at, (run == "" ? "-" : run), load }' "$log")"
    run="$(echo "$last" | awk '{ print $2 }')"
    if [ "$run" = "-" ]; then
      seen=$((count - 1))
    else
      if [ "$run" -lt "$bar" ]; then under=$((under + 1)); else under=0; fi
      if [ "$under" -ge 2 ]; then
        echo "settled after ${waited} s: ${run} runnable threads, under ${bar} (2 x ${cpus} CPUs) twice in a row; last sample ${last} (at, runnable, 1-minute load)"
        exit 0
      fi
    fi
  fi
  if [ "$waited" -ge "$cap" ]; then
    echo "not settled by the cap, ${cap} s: last sample ${last} (at, runnable threads, 1-minute load); bar ${bar} runnable"
    exit 0
  fi
  sleep 5
done
