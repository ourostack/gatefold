#!/bin/sh
# Probe only (probe/rotate-xctrace): records the app with Instruments' Time Profiler around each turn a UI test asks for.
# The test writes <dir>/turn-<n>.go; this attaches `xctrace record` to the simulator's app (a process on this Mac,
# sampled by the kernel, so the samples neither starve with main nor perturb it), and writes turn-<n>.started once
# xctrace says it is recording, which the test waits for before it turns the iPad.
# Usage: probe-xctrace-watch.sh <marker dir> <trace dir>
dir="$1"; traces="$2"
mkdir -p "$dir" "$traces"
while :; do
  for go in "$dir"/turn-*.go; do
    [ -e "$go" ] || continue
    n=$(basename "$go" .go)
    [ -e "$dir/$n.asked" ] && continue
    : > "$dir/$n.asked"
    pid=$(pgrep -n -x Gatefold)
    echo "$(date -u +%T.%N) $n: app pid ${pid:-none}" >> "$dir/watch.log"
    [ -n "$pid" ] || { echo "no app" > "$dir/$n.started"; continue; }
    xcrun xctrace record --template 'Time Profiler' --attach "$pid" --time-limit 6s --no-prompt \
      --output "$traces/$n.trace" > "$dir/$n.record.log" 2>&1 &
    i=0
    while [ $i -lt 150 ]; do
      grep -qi 'recording' "$dir/$n.record.log" 2>/dev/null && break
      sleep 0.1; i=$((i + 1))
    done
    sleep 0.5
    echo "$(date -u +%T.%N) $n: started after $i polls: $(head -c 300 "$dir/$n.record.log" | tr '\n' ' ')" >> "$dir/watch.log"
    date -u +%T.%N > "$dir/$n.started"
  done
  sleep 0.2
done
