#!/bin/sh
# Probe (render-server wait): whenever ui.log gets a `TURNRS sample launch <n> arm <arm>` line
# (TurnRenderWaitUITests), samples the simulator's render server (its backboardd) and the app, each for 30 s at 1 ms,
# into OUT/rs-<n>-<arm>-backboardd.txt and OUT/rs-<n>-<arm>-app.txt. A failed lookup or sample is noted in OUT/sampler.log.
#   sh scripts/probe-render-sampler.sh UI_LOG OUT
ui="$1" out="$2"
mkdir -p "$out"
seen=0
while :; do
  n="$(grep -c '^TURNRS sample launch' "$ui" 2>/dev/null)" || n=0
  while [ "$seen" -lt "$n" ]; do
    seen=$((seen + 1))
    line="$(grep '^TURNRS sample launch' "$ui" | sed -n "${seen}p")"
    tag="$(echo "$line" | awk '{print $4 "-" $6}')"
    bb="$(pgrep -f 'RuntimeRoot/usr/libexec/backboardd' | head -1)"
    app="$(pgrep -x Gatefold | tail -1)"
    echo "$(date -u +%T) $line: backboardd ${bb:-none}, app ${app:-none}" >> "$out/sampler.log"
    [ -n "$bb" ] && { sudo -n sample "$bb" 30 1 -mayDie -file "$out/rs-$tag-backboardd.txt" > /dev/null 2>> "$out/sampler.log" & }
    [ -n "$app" ] && { sudo -n sample "$app" 30 1 -mayDie -file "$out/rs-$tag-app.txt" > /dev/null 2>> "$out/sampler.log" & }
  done
  sleep 0.5
done
