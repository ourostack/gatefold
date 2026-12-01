#!/bin/sh
# Probe only, never merged: who streams the app's logs while no `log` process runs (probe run 46591728882 found none
# during a UI test, yet the rig probe found the app's main thread in `_os_activity_stream_reflect`).
#   probe-stream-clients.sh --every <s> <file>   appends a sample every <s> seconds until killed
# Each sample has:
#   - every diagnosticd and logd process, and the processes at the other end of their Unix sockets (lsof -U: a peer's
#     socket address matches the daemon socket's "->" address), with their commands;
#   - a 1 s `sample` of the Gatefold app's main thread: how many of its stack lines are in _os_activity_stream_reflect,
#     the stream-mode path, of how many.
set -u
every="$2"
out="$3"
peers() {
  # lsof -F: p<pid>, c<command>, d<device: the socket's own address>, n<name: "->0x<peer address>" when connected>.
  sudo lsof -nP -U -F pcdn 2>/dev/null | awk '
    /^p/ { pid = substr($0, 2); next }
    /^c/ { cmd[pid] = substr($0, 2); next }
    /^d/ { dev = substr($0, 2); next }
    /^n/ { n = substr($0, 2); own[dev] = pid; if (n ~ /^->0x/) { peer[pid "|" dev] = substr(n, 3) }; next }
    END {
      for (k in peer) {
        split(k, a, "|"); p = a[1]
        if (cmd[p] !~ /^(diagnosticd|logd|logd_sim)$/) continue
        q = own[peer[k]]
        if (q != "" && q != p) seen[cmd[p] " " p " <- " cmd[q] " " q]++
      }
      for (s in seen) print "    " s " (" seen[s] " sockets)"
    }' | sort
}
while :; do
  {
    echo "=== $(date -u +%T) sample"
    ps -axo pid=,etime=,command= | awk '$3 ~ /(^|\/)(diagnosticd|logd|logd_sim)$/ { sub(/^ +/, ""); print "  daemon " $0 }'
    echo "  socket peers:"
    peers
    app=$(pgrep -f 'Gatefold\.app/Gatefold( |$)' | head -1)
    if [ -n "$app" ]; then
      sample "$app" 1 -file "$RUNNER_TEMP/s.txt" > /dev/null 2>&1
      mkdir -p "$RUNNER_TEMP/samples" && cp "$RUNNER_TEMP/s.txt" "$RUNNER_TEMP/samples/$(date -u +%H%M%S).txt"
      total=$(awk '/Thread_[0-9]+.*DispatchQueue_1: com.apple.main-thread/{on=1; next} /^ *[0-9]+ Thread_/{on=0} on' "$RUNNER_TEMP/s.txt" | grep -c . || true)
      hits=$(awk '/Thread_[0-9]+.*DispatchQueue_1: com.apple.main-thread/{on=1; next} /^ *[0-9]+ Thread_/{on=0} on' "$RUNNER_TEMP/s.txt" | grep -c _os_activity_stream_reflect || true)
      echo "  app $app main thread: $hits of $total stack lines in _os_activity_stream_reflect"
    else
      echo "  app: not running"
    fi
  } >> "$out"
  sleep "$every"
done
