#!/bin/sh
# Holds the first test until the runner's setup load has settled (probe), read from the load sampler's own log:
#   ci-settle.sh <load.log> <cap seconds>
# Setup leaves the runner far past its CPUs: in the log-stream A/B (run 47434591531, ipad-taps-rest) the 1-minute
# load was 300 to 446 between 22:05 and 22:12, as the simulator's first-boot daemons ran (amsaccountsd, assistantd,
# itunescloudd, suggestd), and still 171 when the first test started at 22:14. This waits for two load.log samples in a
# row, taken after it began, whose 1-minute load is under twice the CPUs, and ends by <cap> whatever the load. It says
# how long it waited and the load and runnable threads it ended on, so the wait itself is measured. No fixed sleep: it
# reads each new sample as ci-load-sample.sh writes it (every 20 s).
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
    # `== HH:MM:SS { 1m 5m 15m }`, then its `cpu: ... runnable N (simulator M) ...` line.
    last="$(awk '/^== [0-9]/ { load = $4; at = $2 } /^cpu: / { run = $0; sub(/.*runnable /, "", run); sub(/,.*/, "", run) } END { print at, load, run }' "$log")"
    load="$(echo "$last" | awk '{ print $2 }')"
    if awk -v l="$load" -v b="$bar" 'BEGIN { exit !(l + 0 < b) }'; then under=$((under + 1)); else under=0; fi
    if [ "$under" -ge 2 ]; then
      echo "settled after ${waited} s: load ${load} under ${bar} (2 x ${cpus} CPUs) twice in a row; last sample ${last}"
      exit 0
    fi
  fi
  if [ "$waited" -ge "$cap" ]; then
    echo "not settled by the cap, ${cap} s: last sample ${last} (at, 1-minute load, runnable threads); bar ${bar}"
    exit 0
  fi
  sleep 5
done
