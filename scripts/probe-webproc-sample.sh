#!/bin/sh
# Probe only (gatefold#94): stacks of each new web content process from its launch through its first navigation.
#   probe-webproc-sample.sh <webkit.log> <dir>
# Each fresh process's first navigation waits 2 to 6 s inside the process, between the app's policy answer and the
# process acting on it (probe run 48086690740).
# Ends itself after 45 min. Stacks only: no page text.
log="$1" dir="$2"; mkdir -p "$dir"
end=$(( $(date +%s) + 45 * 60 ))
: >> "$log"
tail -n 0 -F "$log" 2>/dev/null | while read -r line; do
  [ "$(date +%s)" -gt "$end" ] && break
  case "$line" in
    *"WebProcessProxy::didFinishLaunching:"*)
      pid=$(printf '%s\n' "$line" | sed -nE 's/.*\[PID=([0-9]+)\] WebProcessProxy::didFinishLaunching:.*/\1/p')
      [ -n "$pid" ] || continue
      echo "$(date -u +%T.%N | cut -c1-12) sampling web process $pid" >> "$dir/samples.log"
      # sample, not spindump: spindump runs one at a time and was still writing when the job ended (run 48095967286).
      sample "$pid" 7 -mayDie -file "$dir/wc-$pid.sample.txt" > /dev/null 2>&1 & ;;
  esac
done
