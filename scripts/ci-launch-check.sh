#!/bin/sh
# Launches the app once with no XCTest attached, as Real unfold does (`simctl launch -GatefoldUITest YES`), opens a book,
# and fails on a crash. A pull request runs no UI shard (app.yml's `native`), so before this nothing launched a pull
# request's app before it merged: #1141 crashed it during every open (SIGSEGV at 0x0 in the turn ledger, UI-test code
# only) and merged, and main's run 47858750721 lost all 61 shards and Real unfold to it.
#   ci-launch-check.sh <udid> <Gatefold.app> <out dir> [bound in seconds, default 150]
# Fails (exit 1) on a Gatefold crash report written since the launch, or on the app gone before the bound with none.
# Passes when the app is still running at the bound, with the book's first page shown or not: a starved runner's open
# can be slow, and slow is the shards' to judge, not this check's. A crash report that is the runner's
# (scripts/ci-bootstrap.py crash: its disk failing to read a mapped file back) is a warning, never the app's failure.
# <out dir> gets the app's `reader` lines (no page text) and any crash reports, for the job's artifact.
#   ci-launch-check.sh --selftest   checks the verdict on made-up states, offline
set -u
here="$(dirname "$0")"
id=bot.ouro.gatefold
reports="${GATEFOLD_CRASH_REPORTS:-$HOME/Library/Logs/DiagnosticReports}"

note() { echo "$(date -u +%T) launch-check: $*"; }

# The app's crash reports since <mark>, one path a line.
crashes_since() { find "$reports" -type f -name 'Gatefold*' -newer "$1" 2>/dev/null || true; }

# verdict <mark> <out> <gone: true|false> <ready: true|false>: says what the launch showed, copies any crash report to
# <out>, and returns 1 when the app crashed or ended.
verdict() {
  mark="$1"; out="$2"; gone="$3"; ready="$4"
  found="$(crashes_since "$mark")"
  if [ -n "$found" ]; then
    runner=1
    for f in $found; do
      cp "$f" "$out/" 2>/dev/null || true
      python3 -I "$here/ci-bootstrap.py" crash "$f" >/dev/null 2>&1 || runner=0
    done
    if [ "$runner" = 1 ]; then
      echo "::warning title=The runner, not the app::The launch check's crash report is the runner's disk failing (scripts/ci-bootstrap.py crash), not the app's."
      return 0
    fi
    for f in $found; do
      why="$(grep -o -E '"(exception|termination)" : \{[^}]*\}' "$f" | tr '\n' ' ' | cut -c1-300 || true)"
      echo "::error title=The app crashed on launch::$(basename "$f"), with no XCTest attached (-GatefoldUITest YES, a book opened), $([ "$ready" = true ] && echo "after" || echo "before") its first page showed: ${why:-no exception in the report}"
    done
    return 1
  fi
  if [ "$gone" = true ]; then
    echo "::error title=The app ended on launch::The app ended $([ "$ready" = true ] && echo "after" || echo "before") its first page showed, with no XCTest attached (-GatefoldUITest YES, a book opened), and left no crash report."
    return 1
  fi
  [ "$ready" = true ] && note "the app opened the book and kept running" \
    || echo "::warning title=Launch check::The app kept running but hadn't shown the book's first page by the bound; no crash."
  return 0
}

if [ "${1:-}" = --selftest ]; then
  t="$(mktemp -d)"
  export GATEFOLD_CRASH_REPORTS="$t/reports"
  reports="$GATEFOLD_CRASH_REPORTS"
  mkdir -p "$reports" "$t/out"
  touch "$reports/Gatefold-old.ips"
  sleep 1
  touch "$t/mark"
  fail=0
  check() { # <want status> <name> <gone> <ready>
    verdict "$t/mark" "$t/out" "$3" "$4" > "$t/said" 2>&1; got=$?
    if [ "$got" != "$1" ]; then echo "FAIL $2: exit $got, want $1"; cat "$t/said"; fail=1; else echo "ok   $2"; fi
  }
  check 0 "a report from before the launch is not this launch's" false true
  check 0 "a slow open that kept running passes" false false
  check 1 "the app gone with no report fails" true false
  sleep 1
  printf '%s\n' '{"app_name":"Gatefold"}' '{"exception" : {"type":"EXC_BAD_ACCESS","signal":"SIGSEGV","subtype":"KERN_INVALID_ADDRESS at 0x0000000000000000"}}' > "$reports/Gatefold-new.ips"
  check 1 "a crash report since the launch fails, though the app was seen running" false true
  grep -q "SIGSEGV" "$t/said" || { echo "FAIL the error names the report's exception"; fail=1; }
  [ -f "$t/out/Gatefold-new.ips" ] || { echo "FAIL the report is kept"; fail=1; }
  exit $fail
fi

udid="$1"
app="$2"
out="$3"
bound="${4:-150}"
mkdir -p "$out"
log="$out/reader.log"
pidf="$out/stream.pid"
mark="$out/mark"
# The unit tests' job runs this after its tests, whose host is this same app, already installed: an install of its
# own took 70 and 81 s of a 2 min check (runs 47891750754, 47882793065). It installs only when the app is missing.
installStart=$(date +%s)
if xcrun simctl get_app_container "$udid" "$id" app > /dev/null 2>&1; then
  note "the app is installed already (the unit tests' host); no install"
elif ! xcrun simctl install "$udid" "$app"; then
  echo "::error title=Launch check::simctl couldn't install the app, so it was never launched."
  exit 1
else
  note "installed in $(($(date +%s) - installStart)) s"
fi
[ -n "${SIM_READY_AT:-}" ] && note "the simulator finished booting $((installStart - SIM_READY_AT)) s before this check"
: > "$log"
# The stream's own pid is kept, so both it and its filter end with this script (as scripts/ci-warm-metal.sh).
# shellcheck disable=SC2016
sh -c 'echo $$ > "$1"; exec xcrun simctl spawn "$0" log stream --style compact \
  --predicate "subsystem == \"bot.ouro.gatefold\" AND category == \"reader\"" 2>/dev/null' "$udid" "$pidf" \
  | grep --line-buffered -v "text:" >> "$log" &
filter=$!
stop() { kill "$(cat "$pidf" 2>/dev/null)" "$filter" 2>/dev/null; }
trap stop EXIT INT TERM
touch "$mark"
started=$(date +%s)
if ! xcrun simctl launch --terminate-running-process "$udid" "$id" -GatefoldUITest YES -GatefoldFakeCloud YES -GatefoldSkipWelcome YES \
  -GatefoldSignedIn YES -GatefoldReset YES -GatefoldDownloadAll YES \
  -GatefoldOpenBook gutenberg-pride-and-prejudice -GatefoldGoTo 0.31 > /dev/null 2> "$out/launch.err"; then
  cat "$out/launch.err" >&2
  sleep 10
  verdict "$mark" "$out" true false
  exit 1
fi
alive() { pgrep -f 'Gatefold\.app/Gatefold( |$)' > /dev/null; }
ready=false; gone=false; readyAt=0
# Until the bound, or 15 s after the first page showed: #1141's crash came during the open, and a crash just after
# it is the same failure.
while [ $(($(date +%s) - started)) -lt "$bound" ]; do
  if ! alive; then gone=true; break; fi
  if [ "$ready" = false ] && grep -Eq "first page (forced )?ready|open: page shown" "$log"; then
    ready=true; readyAt=$(date +%s)
    note "first page shown after $((readyAt - started)) s"
  fi
  if [ "$ready" = true ] && [ $(($(date +%s) - readyAt)) -ge 15 ]; then break; fi
  sleep 1
done
# A crash report lands a few seconds after the app dies.
if [ "$gone" = true ]; then
  note "the app is gone after $(($(date +%s) - started)) s; waiting up to 20 s for its crash report"
  n=0
  while [ -z "$(crashes_since "$mark")" ] && [ $n -lt 20 ]; do sleep 1; n=$((n + 1)); done
fi
xcrun simctl terminate "$udid" "$id" > /dev/null 2>&1
stop
verdict "$mark" "$out" "$gone" "$ready"
