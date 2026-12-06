#!/bin/sh
# Probe only (gatefold#1063): opens three books one after another as taps would (`-GatefoldOpenTour`), each closed 2 s
# after its page and the next tapped 3 s later, with no books open behind the shelf, no XCUITest (accessibility off)
# and no live log stream. Launches alternate between two arms, so the arms share the machine's state:
#   off: as main does;  handoff: a closing book hands its last web view to the next book (`-GatefoldProbeHandoff`).
# Then one more launch (off) records a Time Profiler trace of every process from before the second tap to after its
# page, summarized for the second book's page process (probe-xctrace.py).
# Each launch's log is read afterwards with `log show` into <out>/<arm>/launch-<i>/reader.log.
#   probe-tour.sh <udid> <out dir> [launches per arm, default 3]
set -u
udid="$1"
out="$2"
n="${3:-3}"
id=bot.ouro.gatefold
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
note() { echo "$(date -u +%T) tour: $*" >> "$out/probe.log"; }
predicate='subsystem == "bot.ouro.gatefold" OR (subsystem == "com.apple.WebKit" AND category IN {"Loading", "Process"} AND process == "Gatefold")'
tour=gutenberg-pride-and-prejudice,gutenberg-dracula,gutenberg-frankenstein
xcrun simctl spawn "$udid" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool false
note "cpus $(sysctl -n hw.ncpu), load $(sysctl -n vm.loadavg)"

# launch <dir> <handoff YES|NO> [profile]
launch() {
  dir="$1"
  mkdir -p "$dir"
  xcrun simctl terminate "$udid" "$id" > /dev/null 2>&1
  sleep 3
  if [ "${3:-}" = profile ]; then
    # Recording first: xctrace took 27 to 46 s to start recording on CI (run 47625631418), so the app launches once
    # it says it is recording, and the trace covers the whole tour.
    xcrun xctrace record --template 'Time Profiler' --all-processes --time-limit 100s --no-prompt \
      --output "$dir/open.trace" > "$dir/xctrace.out" 2>&1 &
    xp=$!
    for _ in $(seq 1 120); do grep -q "Ctrl-C to stop" "$dir/xctrace.out" 2>/dev/null && break; sleep 1; done
    # The trace's start-date (toc.xml) says which. Whether the recording starts at that line or up to 46 s later, 100 s from either covers a tour launched now + 40 s.
    sleep 40
    note "$dir: xctrace says: $(head -2 "$dir/xctrace.out" | tr '\n' ' ')"
  fi
  since=$(date '+%Y-%m-%d %H:%M:%S')
  note "$dir: launching, handoff $2, load $(sysctl -n vm.loadavg)"
  xcrun simctl launch "$udid" "$id" -GatefoldUITest YES -GatefoldFakeCloud YES -GatefoldSkipWelcome YES \
    -GatefoldSignedIn YES -GatefoldReset YES -GatefoldDownloadAll YES -GatefoldNoWarmReaders YES \
    -GatefoldTourDelay 12 -GatefoldTourRest 3 -GatefoldProbeHandoff "$2" \
    -GatefoldOpenTour "$tour" > /dev/null 2>&1 \
    || note "$dir: launch failed"
  sleep 60
  if [ "${3:-}" = profile ]; then
    wait "$xp" || note "$dir: xctrace record failed: $(tail -3 "$dir/xctrace.out")"
  fi
  xcrun simctl terminate "$udid" "$id" > /dev/null 2>&1
  sleep 2
  xcrun simctl spawn "$udid" log show --start "$since" --style compact --predicate "$predicate" 2>/dev/null \
    | grep -v "text:" > "$dir/reader.log"
  note "$dir: $(wc -l < "$dir/reader.log") lines; tour lines $(grep -c 'tour: ' "$dir/reader.log")"
}

# Paired arms measured in run 47625631418; this run only profiles.
for i in $(seq 1 "$n"); do
  launch "$out/off/launch-$i" NO
  launch "$out/handoff/launch-$i" YES
done

prof="$out/profile/launch-1"
launch "$prof" NO profile
if [ -d "$prof/open.trace" ]; then
  xcrun xctrace export --input "$prof/open.trace" --toc > "$prof/toc.xml" 2> "$prof/export.err"
  xcrun xctrace export --input "$prof/open.trace" \
    --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > "$prof/time-profile.xml" 2>> "$prof/export.err"
  # The second open's page process, from the page timing it logged.
  pid=$(grep "probe: page timing" "$prof/reader.log" | sed -n 2p | sed -E 's/.*page process Optional\(([0-9]+)\).*/\1/')
  note "profile: second open's page process $pid; time-profile $(wc -c < "$prof/time-profile.xml") bytes"
  python3 "$here/probe-xctrace.py" "$prof/time-profile.xml" "$pid" "$prof/reader.log" > "$prof/summary.txt" 2>&1
  cat "$prof/summary.txt" | head -150
  gzip -f "$prof/time-profile.xml"
  mv "$prof/open.trace" /tmp/ 2>/dev/null  # not uploaded with the results
fi
note "done"
exit 0
