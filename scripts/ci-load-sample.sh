#!/bin/sh
# Samples what makes the runner's load (gatefold#39, #404, #487), every <interval> seconds for the whole job:
#   ci-load-sample.sh <out file> [interval]   run in the background
# The load average counts runnable threads, not busy CPUs: these runners have 3 CPUs (`cpus` below), so a load of 450
# means about 150 threads waiting for each CPU, and the busiest processes by %CPU (the 8 lines under each `==`) can't
# say whose threads those are. So each sample also counts the runnable threads by process, and splits the CPU between
# the host and the simulator (a process whose path is inside a simulator runtime or device). Every process with a
# runnable thread goes to <out file>.threads, one line a sample, for the long tail the 8 busiest leave out. Each
# sample's `nice:` line gives the priority of the apps installed on the simulator (the app under test, its test
# runner) and the runner's agent, and how many of the simulator's own processes scripts/ci-runner-priority.py has
# lowered, so a starved app's report shows whether it was waiting at a lower priority. Names and numbers only.
set -u
out="$1"
every="${2:-20}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ci-load-sample.XXXXXX")"
echo "== cpus $(sysctl -n hw.ncpu) ($(sysctl -n hw.physicalcpu) physical), memory $(($(sysctl -n hw.memsize) / 1073741824)) GB" >> "$out"
while :; do
  {
    echo "== $(date -u +%T) $(sysctl -n vm.loadavg)"
    # Memory beside the load (gatefold#404): a 7 GB runner that swaps looks like a frozen CPU. Free memory (percent,
    # the system's own figure), swap in use, the pages compressed and swapped out so far, and the processes' total RSS.
    echo "memory: free $(sysctl -n kern.memorystatus_level 2>/dev/null || echo ?)%, swap $(sysctl -n vm.swapusage 2>/dev/null | sed 's/.*used = \([0-9.]*M\).*/\1/'), $(vm_stat 2>/dev/null | awk '/Pages occupied by compressor/ { c = $NF + 0 } /Swapouts/ { s = $NF + 0 } END { printf "compressor %d pages, swapouts %d", c, s }'), rss $(ps -Ao rss= | awk '{ t += $1 } END { printf "%d MB", t / 1024 }')"
    ps -Aceo pcpu=,rss=,comm= -r | head -8
    # The reader's memory, busy or not: the app under test and each web content process, which hold its chapters, by
    # their footprint (the dirty memory the system counts against an app; RSS also counts the libraries all share).
    for p in $(pgrep -x Gatefold) $(pgrep -x com.apple.WebKit.WebContent); do
      footprint -p "$p" 2>/dev/null | awk 'NR == 2 { for (i = 1; i <= NF; i++) if ($i == "Footprint:") { v = $(i + 1); u = $(i + 2) } } END { if (u == "KB") v /= 1024; if (u == "GB") v *= 1024; if (u == "B") v = 0; printf "%.0f\n", v }'
    done | awk '{ t += $1; s = s sep $1; sep = " + " } END { printf "reader footprint: %d MB (%s; the app first)\n", t, NR ? s : "none" }'
    ps -Ao pid=,ppid=,pcpu=,nice=,comm= > "$tmp/procs"
    # One line per thread; its last three fields are the process, its parent and the thread's state (R runnable, U
    # blocked). The sampler's own commands (this ps, whose thread is runnable as it looks) are left out of every count:
    # they added one runnable thread to each sample, and the settle's bar is 6 (scripts/ci-settle.sh).
    ps -AM -o pid=,ppid=,state= > "$tmp/threads"
    : > "$tmp/who"
    awk -v ncpu="$(sysctl -n hw.ncpu)" -v top="$tmp/top" -v who="$tmp/who" -v me="$$" '
      # In the simulator: a path inside a simulator runtime or device, or any process under a launchd_sim. Most of
      # the simulator'"'"'s daemons run from the runtime'"'"'s cryptex as plain /usr/libexec/... paths (probe run
      # 48001934090: announced, assetsd, triald, siriknowledged under launchd_sim), which the path alone counted as
      # the host'"'"'s.
      function insim(p,   q, i) {
        if (path[p] ~ /RuntimeRoot\/|CoreSimulator\/Devices\//) return 1
        for (q = parent[p]; i < 12 && q != "" && q > 1; i++) { if (names[q] == "launchd_sim") return 1; q = parent[q] }
        return 0
      }
      FNR == NR {
        pid = $1; parent[pid] = $2; cpus[pid] = $3; nices[pid] = $4
        sub(/^ *[0-9]+ +[0-9]+ +[0-9.]+ +-?[0-9]+ +/, "")
        path[pid] = $0
        name = $0; sub(/.*\//, "", name); names[pid] = name
        next
      }
      FNR == 1 {
        for (pid in path) {
          sim[pid] = insim(pid); name = names[pid]; cpu = cpus[pid]; nice = nices[pid]
          procs++; sprocs += sim[pid]
          if (sim[pid]) scpu += cpu; else hcpu += cpu
          if (path[pid] ~ /\/data\/Containers\/Bundle\//) apps = apps sprintf(", %s %d", name, nice)
          else if (name == "Runner.Worker" || name == "Runner.Listener") apps = apps sprintf(", %s %d", name, nice)
          else if (sim[pid]) { own++; if (nice > 0) lowered++ }
        }
        next
      }
      {
        pid = $(NF - 2)
        if ($(NF - 1) == me || pid == me) { mine++; next }
        all++
        if ($NF ~ /^R/) { run++; if (!byproc[pid]++) { rprocs++; if (sim[pid]) srprocs++ }; if (sim[pid]) srun++ }
        else if ($NF ~ /^U/) blocked++
      }
      END {
        printf "cpu: host %d%%, simulator %d%% of %d%%; threads %d, runnable %d (simulator %d), blocked %d\n",
          hcpu, scpu, ncpu * 100, all, run, srun, blocked
        printf "processes: %d (simulator %d), with a runnable thread %d (simulator %d); the sampler'"'"'s own %d threads left out\n", procs, sprocs, rprocs, srprocs, mine
        printf "nice: %s; simulator processes lowered %d of %d\n", (apps == "" ? "no app or agent" : substr(apps, 3)), lowered, own
        for (p in byproc) printf "%d %s%s\n", byproc[p], (p in names ? names[p] : p), (sim[p] ? "*" : "") > top
        # Who holds the count: each process with 2 or more runnable threads, by its path and its parents up to
        # launchd_sim or launchd, for `who:` below.
        for (p in byproc) if (byproc[p] >= 2 && p in path) {
          chain = ""; q = parent[p]
          for (i = 0; i < 8 && q != "" && q > 0; i++) {
            chain = chain sprintf(" < %s (%s)", (q in path ? path[q] : "?"), q)
            if (names[q] == "launchd_sim" || q == 1) break
            q = parent[q]
          }
          printf "%s who: %s (pid %s, %d runnable)%s\n", p, path[p], p, byproc[p], chain > who
        }
      }' "$tmp/procs" "$tmp/threads"
    { printf "%s" "$(date -u +%T)"; sort -rn "$tmp/top" 2>/dev/null | awk '{ $1 = $1; printf " %s,", $0 }' | sed 's/,$//'; echo; } >> "$out.threads"
    # Once a process: the first sample it held 2 or more runnable threads.
    while read -r pid line; do
      grep -qx "$pid" "$tmp/seen" 2>/dev/null && continue
      echo "$pid" >> "$tmp/seen"
      echo "$(date -u +%T) $line" >> "$out.threads"
    done < "$tmp/who"
    printf "runnable threads (* in the simulator):"
    sort -rn "$tmp/top" 2>/dev/null | head -8 | awk '{ $1 = $1; printf " %s,", $0 }' | sed 's/,$//'
    echo
    # The reader's CPU time so far: the app under test and each web content process, so a stretch of reading can be
    # costed from two samples' difference (gatefold#94: a web view waiting in the window keeps its page process busy?).
    for p in $(pgrep -x Gatefold) $(pgrep -x com.apple.WebKit.WebContent); do ps -o pid=,time=,comm= -p "$p"; done | awk '
      { n = split($2, t, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + t[i]
        c = $0; sub(/^ *[0-9]+ +[0-9:.]+ +/, "", c); sub(/.*\//, "", c); sub(/^com\.apple\.WebKit\./, "", c)
        out = out sprintf("%s%s %d %.2f s", sep, c, $1, s); sep = ", " }
      END { printf "reader cpu time: %s\n", NR ? out : "none" }'
    : > "$tmp/top"
  } >> "$out" 2>&1
  sleep "$every"
done
