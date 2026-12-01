#!/usr/bin/env bash
# Probe only (not for merge): does a launchd disabled list written into a new device before its first boot keep the
# first-boot jobs (.github/scripts/quiet-sim.labels) from starting?
#   probe-preboot.sh write <udid>   before the first boot: writes every label as disabled to each candidate path
#   probe-preboot.sh read <udid>    from the boot: at the first launchctl answer, each label's state, then where launchd
#                                   keeps its own list (it writes one for a marker `launchctl disable`)
# Logs PROBE lines to $RUNNER_TEMP/preboot.log, with seconds since the boot was asked for.
set -u
mode="$1" udid="$2"
log="${RUNNER_TEMP:-/tmp}/preboot.log"
dev="$HOME/Library/Developer/CoreSimulator/Devices/$udid"
labels="$(dirname "$0")/../.github/scripts/quiet-sim.labels"
names() { sed -e 's/#.*//' -e 's/[[:space:]]//g' "$labels" | grep -v '^$'; }
# Where launchd_sim might read the list: the runtime's own path under the device's data, and the shapes iOS uses.
CANDIDATES="data/private/var/db/com.apple.xpc.launchd data/var/db/com.apple.xpc.launchd data/db/com.apple.xpc.launchd"

if [ "$mode" = write ]; then
  {
    echo "PROBE write: device $udid, data $(ls "$dev/data" 2>/dev/null | tr '\n' ' ')"
    for c in $CANDIDATES; do
      mkdir -p "$dev/$c"
      python3 -I - "$dev/$c/disabled.plist" $(names) <<'EOF'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({n: True for n in sys.argv[2:]}, f, fmt=plistlib.FMT_XML)
EOF
      echo "PROBE write: $c/disabled.plist, $(names | wc -l | tr -d ' ') labels"
    done
    rt="$(xcrun simctl list devices -j | python3 -I -c 'import json,sys; u=sys.argv[1]; print(next(k for k,v in json.load(sys.stdin)["devices"].items() for d in v if d["udid"]==u))' "$udid")"
    root="$(xcrun simctl list runtimes -j | python3 -I -c 'import json,sys; r=sys.argv[1]; print(next(x.get("runtimeRoot","") for x in json.load(sys.stdin)["runtimes"] if x["identifier"]==r))' "$rt")"
    echo "PROBE runtime root: $root"
    strings -a "$root/sbin/launchd_sim" 2>/dev/null | grep -nE "disabled|DisableAllowed|com\.apple\.xpc\.launchd|/var/db" | head -30 | sed 's/^/PROBE launchd_sim strings: /'
  } >> "$log" 2>&1
  exit 0
fi

# read: from the boot, wait for launchd to answer (2 s polls, up to 420 s), then each label's state.
t0=$SECONDS
{
  until xcrun simctl spawn "$udid" launchctl print system > /dev/null 2>&1; do
    (( SECONDS - t0 > 420 )) && { echo "PROBE read: launchd never answered in 420 s"; exit 0; }
    sleep 2
  done
  echo "PROBE read: launchd answered $(( SECONDS - t0 )) s after the boot began"
  disabled="$(xcrun simctl spawn "$udid" launchctl print-disabled system 2>&1)"
  echo "PROBE print-disabled system: $(printf '%s\n' "$disabled" | grep -c '=> disabled\|=> true') disabled entries"
  printf '%s\n' "$disabled" | head -60 | sed 's/^/PROBE   /'
  running=0 loaded=0 absent=0
  for n in $(names); do
    p="$(xcrun simctl spawn "$udid" launchctl print "system/$n" 2>&1)"
    if printf '%s' "$p" | grep -q "Could not find service"; then s=absent; absent=$((absent + 1))
    else
      s="$(printf '%s\n' "$p" | sed -nE 's/^[[:space:]]*state = (.*)$/\1/p' | head -1)"; loaded=$((loaded + 1))
      [ "$s" = running ] && running=$((running + 1))
    fi
    echo "PROBE label $n: ${s:-loaded, no state}"
  done
  echo "PROBE labels at the first answer: $running running, $loaded loaded, $absent not loaded (of $(names | wc -l | tr -d ' '))"
  # Where launchd keeps its own list: disable a marker label, then find the file it wrote.
  touch "${RUNNER_TEMP:-/tmp}/marker"
  xcrun simctl spawn "$udid" launchctl disable system/com.gatefold.probe.marker 2>&1 | sed 's/^/PROBE marker disable: /'
  sleep 2
  find "$dev" -name 'disabled*.plist' 2>/dev/null | while read -r f; do
    echo "PROBE list file: ${f#"$dev"/} ($( [ "$f" -nt "${RUNNER_TEMP:-/tmp}/marker" ] && echo "written by the marker" || echo "not touched"))"
  done
  echo "PROBE read: done $(( SECONDS - t0 )) s after the boot began"
} >> "$log" 2>&1
