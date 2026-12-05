#!/bin/sh
# Probe (quiet runner): drops the simulator's info and debug logging, system-wide, to cut what its diagnosticd relays
# to the host's (run 47474723539: diagnosticd, simulator and host, median 56% CPU of 3, turning each event into JSON
# and back). Every subsystem our scripts read keeps the level it had: bot.ouro.gatefold (reader.log, place.log, the
# hang watch, the warm and unfold streams), com.apple.runningboard (rb.log, unfold-verdicts) and com.apple.WebKit
# (ci-app-log.sh's launch lines). Each mode is read before and after, into OUT.
#   sh scripts/probe-log-quiet.sh UDID OUT
udid="$1" out="$2"
KEEP="bot.ouro.gatefold com.apple.runningboard com.apple.WebKit"
lc() { xcrun simctl spawn "$udid" log config "$@" 2>&1; }
# DEBUG, INFO, DEFAULT or OFF from `log config --status` output, else nothing.
level_of() { grep -oE '\b(DEBUG|INFO|DEFAULT|OFF)\b' | head -1 | tr 'A-Z' 'a-z'; }
{
  echo "== $(date -u +%T) before"
  echo "-- system"; lc --status
  for s in $KEEP; do
    st="$(lc --status --subsystem "$s")"
    echo "-- $s"; echo "$st"
    lvl="$(echo "$st" | level_of)"
    eval "keep_$(echo "$s" | tr '.' '_')=\"${lvl:-info}\""
  done
  lc --mode "level:default"; echo "system set to level:default: exit $?"
  for s in $KEEP; do
    eval "lvl=\$keep_$(echo "$s" | tr '.' '_')"
    lc --subsystem "$s" --mode "level:$lvl"; echo "$s kept at level:$lvl: exit $?"
  done
  echo "== $(date -u +%T) after"
  echo "-- system"; lc --status
  for s in $KEEP; do echo "-- $s"; lc --status --subsystem "$s"; done
} > "$out" 2>&1
exit 0
