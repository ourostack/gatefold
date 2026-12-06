#!/bin/sh
# Probe only (probe/rotate-xctrace): records the app with Instruments' Time Profiler around each turn a UI test asks for.
# The test writes <dir>/turn-<n>.go; this attaches `xctrace record` to the simulator's app (a process on this Mac,
# sampled by the kernel, so the samples neither starve with main nor perturb it), and writes turn-<n>.started once
# xctrace says it is recording, which the test waits for before it turns the iPad.
# xctrace looks for --attach's pid among the device's processes, so it needs the simulator's --device: on the Mac's own
# it says "Cannot find process for provided pid" (run 47567267876).
# Usage: probe-xctrace-watch.sh <marker dir> <trace dir> <simulator udid>
dir="$1"; traces="$2"; udid="$3"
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
    if [ -n "$CAST_CENSUS" ]; then
      # The casts census instead of Instruments: lldb holds the app at every swift_dynamicCast, so nothing here is timed.
      # 16 s: the test asks for the turn about 5 s after this says ready (run 47595881329 stopped at 6 s, before it).
      CASTS_OUT="$traces/$n.casts.txt" CASTS_READY="$dir/$n.lldbready" CASTS_FOR=16 CASTS_EXT=1 \
        xcrun lldb --batch -p "$pid" -o "command script import $(pwd)/scripts/probe_lldb_casts.py" > "$dir/$n.lldb.log" 2>&1 &
      k=0
      while [ $k -lt 600 ] && [ ! -e "$dir/$n.lldbready" ]; do sleep 0.1; k=$((k + 1)); done
      echo "$(date -u +%T.%N) $n: lldb ready after $k polls" >> "$dir/watch.log"
      date -u +%T.%N > "$dir/$n.started"
      continue
    fi
    xcrun xctrace record --template "${XTRACE_TEMPLATE:-Time Profiler}" --device "$udid" --attach "$pid" --time-limit 4s --no-prompt \
      --output "$traces/$n.trace" > "$dir/$n.record.log" 2>&1 &
    xpid=$!
    i=0
    while [ $i -lt 300 ]; do
      grep -qi 'recording' "$dir/$n.record.log" 2>/dev/null && break
      kill -0 "$xpid" 2>/dev/null || break
      sleep 0.1; i=$((i + 1))
    done
    # What the screen showed: the simulator's own video of the turn (probe/rotate-frames), stopped 6 s later.
    xcrun simctl io "$udid" recordVideo --codec=h264 --force "$traces/$n.mp4" > "$dir/$n.video.log" 2>&1 &
    vpid=$!
    j=0
    while [ $j -lt 50 ]; do
      grep -qi 'recording started' "$dir/$n.video.log" 2>/dev/null && break
      kill -0 "$vpid" 2>/dev/null || break
      sleep 0.1; j=$((j + 1))
    done
    echo "$(date -u +%T.%N) $n: video started after $j polls" >> "$dir/watch.log"
    ( sleep 6; kill -INT "$vpid" ) &
    sleep 0.5
    echo "$(date -u +%T.%N) $n: started after $i polls: $(head -c 300 "$dir/$n.record.log" | tr '\n' ' ')" >> "$dir/watch.log"
    date -u +%T.%N > "$dir/$n.started"
  done
  sleep 0.2
done
