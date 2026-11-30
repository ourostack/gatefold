#!/usr/bin/env bash
# Probe only (not for merge): remove the first-boot jobs while the device boots. Waits for the device's launchd to
# answer (2 s polls, up to 180 s), then runs ci-simulator.py's own `quiet`. Logs PROBE lines with seconds since the boot.
udid="$1" log="${PROBE_EARLY_LOG:-$RUNNER_TEMP/early-quiet.log}" t0=$SECONDS
{
  echo "PROBE early: boot asked for $udid"
  until xcrun simctl spawn "$udid" launchctl print system > /dev/null 2>&1; do
    (( SECONDS - t0 > 180 )) && { echo "PROBE early: launchd never answered in 180 s"; exit 0; }
    sleep 2
  done
  echo "PROBE early: launchd answered $(( SECONDS - t0 )) s after the boot was asked for; free $(sysctl -n kern.memorystatus_level)%, swap $(sysctl -n vm.swapusage | sed 's/.*used = \([0-9.]*M\).*/\1/')"
  python3 -I "$(dirname "$0")/ci-simulator.py" quiet "$udid" 2>&1
  echo "PROBE early: quiet ended $(( SECONDS - t0 )) s after the boot was asked for; free $(sysctl -n kern.memorystatus_level)%, swap $(sysctl -n vm.swapusage | sed 's/.*used = \([0-9.]*M\).*/\1/')"
} >> "$log" 2>&1
