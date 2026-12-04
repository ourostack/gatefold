#!/bin/sh
# Probe only: a cold Metal cache for each launch of FirstTurnUITests, as an install leaves it. The test writes
# <proof>/cold-request-N before launch N and waits for <proof>/cold-done-N. This moves aside every com.apple.metal
# folder in the simulator's data (the apps' Library/Caches and the device's own) and stops this simulator's
# MTLCompilerService processes, so no compiled pipeline survives from the launch before. Each step is logged.
#   ci-cold-metal.sh <udid> <proof dir>   run in the background for the whole test step
set -u
udid="$1"
proof="$2"
data="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data"
aside="$proof/../metal-aside"
mkdir -p "$proof" "$aside"
note() { echo "$(date -u +%T) cold-metal: $*"; }
while :; do
  for req in "$proof"/cold-request-*; do
    [ -e "$req" ] || continue
    n="${req##*-}"
    [ -e "$proof/cold-done-$n" ] && continue
    {
      note "launch $n asked for a cold cache"
      find "$data" -type d -name com.apple.metal 2>/dev/null | while read -r dir; do
        note "moving aside $(du -sk "$dir" | cut -f1) KB, $(find "$dir" -type f | wc -l | tr -d ' ') files: ${dir#"$data"/}"
        mkdir -p "$aside/$n"
        mv "$dir" "$aside/$n/$(echo "${dir#"$data"/}" | tr '/' '_')"
      done
      sim="$(pgrep -f "launchd_sim.*$udid" | head -1)"
      note "this simulator's launchd_sim: ${sim:-none}"
      ps -Aceo pid=,ppid=,lstart=,comm= | grep -i "MTLCompilerService" | while read -r pid ppid rest; do
        mine=no
        p="$ppid"
        while [ -n "$p" ] && [ "$p" -gt 1 ]; do
          if [ "$p" = "$sim" ]; then mine=yes; break; fi
          p="$(ps -o ppid= -p "$p" | tr -d ' ')"
        done
        note "MTLCompilerService pid $pid (parent $ppid, started $rest), this simulator's: $mine"
        if [ "$mine" = yes ]; then kill "$pid" && note "stopped pid $pid"; fi
      done
      note "launch $n: cold"
    } >> "$proof/cold-metal.txt" 2>&1
    echo done > "$proof/cold-done-$n"
  done
  sleep 1
done
