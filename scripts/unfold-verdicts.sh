#!/usr/bin/env bash
# A Real unfold place's verdicts, and the device's state when it went wrong (real-unfold-place.yml's unfold step).
#
#   scripts/unfold-verdicts.sh verdicts OUT PLANNED FAILED STALLED OUT_OF_TIME [UDID]
#     Prints the verdicts in OUT/reader.log and exits 1 when the place is red, always with an ::error:: naming why.
#     FAILED, STALLED and OUT_OF_TIME are the step's flags (1 or 0); PLANNED is how many unfolds it meant to make. When
#     the place is red for any reason but a failed launch (whose own state was printed then), it prints the device's
#     state too, read with UDID. OUT/stream.fault, when scripts/unfold-stream.sh wrote it, is the cause unless a
#     verdict the stream did give lost his words.
#   scripts/unfold-verdicts.sh state OUT UDID launch|end
#     Prints one "device:" line: the simulator's state, Gatefold's pid or last exit (`launchctl list` inside the
#     simulator), and the cause by name when it is one of these: the simulator had shut down, SpringBoard crashed (from
#     OUT/launch.err, a failed launch's errors), or, at the end of the step, the app exited by itself (crash or jetsam),
#     since the step never ends the app it last launched. Never fails.
#   scripts/unfold-verdicts.sh gone OUT UDID WHERE
#     The app was found gone after WHERE (an unfold, a half open): prints why (`exited` below) and writes the cause to
#     OUT/gone.fault for the verdicts. SimLaunchHost (the simulator's launch host) crashed with no Gatefold or
#     SpringBoard report since the job started: the runner's fault, in words scripts/ci-retry.py retries once (main's
#     run 46964257648, 0.66 at d6ee738a). Otherwise the app's, red. Never fails.
#   scripts/unfold-verdicts.sh exited OUT UDID
#     Why the app isn't running, for a stall's dump: the device's state (`state ... end`), each Gatefold, SpringBoard or
#     SimLaunchHost crash report since the job started (OUT/.since) by its exception and termination, and runningboardd's
#     last termination lines on the app while the device answers. Never a report's frames or text. Never fails.
#   scripts/unfold-verdicts.sh why REPORT...
#     Each .ips crash report's exception and termination, one line each (`why_ips`). Never fails.
#   scripts/unfold-verdicts.sh press STATUS CONTROL OUT
#     Classifies a DeviceHub press's answer (.github/scripts/duo/devicehub.swift's exit status). One DeviceHub can't make
#     (1 no DeviceHub process, 2 no such control, 3 not trusted for accessibility) is a broken DeviceHub: it prints the
#     cause as an error, writes it to OUT/press.fault for the verdicts and exits 1. A press DeviceHub refused (4) or any
#     other answer is a warning, as before; 0 is silent, and adds the control to OUT/pressed.controls. A control missing
#     (2) that this place pressed before is "lost", the runner's fault, which scripts/ci-retry.py retries once (main's
#     run 47040260751, 0.31, job 144040931322: Open pressed four times, then gone at the early unfold); one never
#     pressed keeps "has no", which may be our own tooling, and stays red.
#
# Places 0.66 at d56af9f7 and 0.12 at a06546c7 ended "exit code 1" with no cause: under the step's bash -e and
# pipefail, the verdict count with no "reflow check" line (a grep that finds nothing) ended the step before the lines
# that say why. Every count here is allowed to find nothing.
set -uo pipefail

XCRUN="${XCRUN:-xcrun}"
APP_LABEL="UIKitApplication:bot.ouro.gatefold"

within() { perl -e 'alarm shift; exec @ARGV' "$@"; }  # within SECONDS CMD...: a starved host can't hold the step here

state() {
  local out="$1" udid="$2" when="$3" device app pid status causes=""
  device="$(within 20 "$XCRUN" simctl list devices 2>/dev/null | grep -F "($udid)" | head -1 \
    | sed -nE 's/.*\(([A-Za-z ]+)\)[[:space:]]*$/\1/p' || true)"
  app="$(within 20 "$XCRUN" simctl spawn "$udid" launchctl list 2>/dev/null | grep -F "$APP_LABEL" | head -1 || true)"
  pid="$(printf '%s' "$app" | awk '{ print $1 }')"
  status="$(printf '%s' "$app" | awk '{ print $2 }')"
  if [ -z "$app" ]; then app="no Gatefold in launchctl"
  elif [ "$pid" = "-" ]; then app="Gatefold not running, last exit $status"
  else app="Gatefold running (pid $pid)"; fi
  [ "$device" != Shutdown ] || causes="$causes; the simulator had shut down"
  if [ -f "$out/launch.err" ] && grep -q "system shell (SpringBoard" "$out/launch.err"; then
    causes="$causes; the simulator's system shell (SpringBoard) crashed"
  fi
  if [ "$when" = end ] && [ "$device" = Booted ] && [ "$pid" = "-" ]; then
    causes="$causes; the app exited unexpectedly (crash or jetsam), last exit $status"
  fi
  echo "device: ${device:-not listed}; $app$causes"
}

# One .ips crash report's exception and termination: "NAME: exception TYPE (SIGNAL)[, SUBTYPE]; termination NAMESPACE
# CODE (INDICATOR) by PROC". Only those fields: never its threads, frames, or application-specific text, which could
# hold a page's words.
why_ips() {
  python3 -I - "$1" <<'PY' 2>/dev/null || echo "${1##*/}: unreadable"
import json, os, sys
path = sys.argv[1]
with open(path, errors="replace") as f:
    body = json.loads(f.read().split("\n", 1)[1])
exc, term = body.get("exception") or {}, body.get("termination") or {}
e = " ".join(str(v) for v in [exc.get("type") or "no exception", f"({exc['signal']})" if exc.get("signal") else ""] if v)
if exc.get("subtype"):
    e += f", {exc['subtype']}"
t = " ".join(str(v) for v in [term.get("namespace"), term.get("code")] if v not in (None, ""))
if term.get("indicator"):
    t += f" ({term['indicator']})"
if term.get("byProc"):
    t += f" by {term['byProc']}"
print(f"{os.path.basename(path)}: exception {e}; termination {t or 'none recorded'}")
PY
}

# The crash reports since the job started (OUT/.since), the host's and the simulator device's own, one path a line.
reports_since() {
  local out="$1" udid="$2" device dir
  [ -f "$out/.since" ] || return 0
  device="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/Logs"
  for dir in "$HOME/Library/Logs/DiagnosticReports" "$device/CrashReporter" "$device/DiagnosticReports"; do
    [ -d "$dir" ] || continue
    find "$dir" -type f -newer "$out/.since" \( -name '*.ips' -o -name '*.crash' -o -name '*.diag' \) 2>/dev/null | sort
  done
}

exited() {
  local out="$1" udid="$2" f any="" rb
  echo "  $(state "$out" "$udid" end)"
  while IFS= read -r f; do
    case "${f##*/}" in
      Gatefold*|SpringBoard*|SimLaunchHost*) echo "  crash report: $(why_ips "$f")"; any=1 ;;
    esac
  done < <(reports_since "$out" "$udid")
  [ -n "$any" ] || echo "  no Gatefold, SpringBoard or SimLaunchHost crash report since the job started"
  rb="$(within 20 "$XCRUN" simctl spawn "$udid" log show --style compact --last 15m \
    --predicate 'process == "runningboardd" AND eventMessage CONTAINS "bot.ouro.gatefold"' 2>/dev/null \
    | grep -iE 'terminat|exited|jetsam|killed' | tail -3 | cut -c1-240 || true)"
  [ -z "$rb" ] || printf '%s\n' "$rb" | sed 's/^/  runningboardd: /'
  return 0
}

gone() {
  local out="$1" udid="$2" where="$3" names
  echo "the app was gone after $where:"
  exited "$out" "$udid"
  names="$(reports_since "$out" "$udid" | sed 's|.*/||')"
  if printf '%s\n' "$names" | grep -q '^SimLaunchHost' && ! printf '%s\n' "$names" | grep -qE '^(Gatefold|SpringBoard)'; then
    echo "the simulator's launch host (SimLaunchHost) crashed under the app after $where" > "$out/gone.fault"
  else
    echo "the app was gone after $where" > "$out/gone.fault"
  fi
  return 0
}

verdicts() {
  local out="$1" planned="$2" failed="$3" stalled="$4" out_of_time="$5" udid="${6:-}" log spreads all begun
  log="$out/reader.log"
  [ -f "$log" ] || : > "$log"
  begun="$(grep -c "" "$out/marks.log" 2>/dev/null || true)"; begun="${begun:-0}"
  grep -E "reflow check|reflow begins|host size|layout (single|spread|tabletop)|spread: " "$log" | sed -E 's/^[0-9-]+ //' | tail -200 || true
  echo "--- verdicts after an unfold (two columns) ---"
  spreads="$(grep "reflow check" "$log" | grep "columns 2" || true)"
  printf '%s\n' "$spreads" | grep -o "anchor-[a-z]*" | sort | uniq -c || true
  echo "--- every verdict (unfold, half open, fold) ---"
  all="$(grep "reflow check" "$log" || true)"
  printf '%s\n' "$all" | grep -o "anchor-[a-z]*" | sort | uniq -c || true
  echo "--- half-open posture changes ---"
  grep -c "reflow begins: posture" "$log" || true
  echo "--- the app's main thread held a minute or more ---"
  grep -E "main: held [0-9]+ ms" "$log" | awk '{ for (i = 1; i < NF; i++) if ($i == "held" && $(i + 1) >= 60000) print "::warning::the app'"'"'s main thread was held " int($(i + 1) / 1000) " s, ending " $2 }' || true

  local red=""
  # No posture change may have lost his words, and every unfold must have been judged.
  if printf '%s\n' "$all" | grep -q "anchor-lost"; then red="a posture change lost the reader's words"
  # A check that read no words proved nothing: it is never counted as his words kept (gatefold#534). Every line counts,
  # the restore's and the late look's: a later pass doesn't excuse an earlier check that failed.
  elif printf '%s\n' "$all" | grep -q "anchor-unread"; then red="a posture change's check read no words, so it proved nothing"
  # The restore called the spread placed while the screen showed another: the swing opens on it (main run 47455350788).
  elif grep -q "the scroll view shows his words' spread false" "$log"; then red="a restore called the spread placed with the screen off his words"
  fi
  # A place with no words to look for (the open's bare place) can't be judged by words: told, not hidden.
  if printf '%s\n' "$all" | grep -q "anchor-wordless"; then
    echo "::warning::a posture change came while his place had no words, so its check proved nothing ($(printf '%s\n' "$all" | grep -c "anchor-wordless") times)"
  fi
  # Its verdicts printed, a run cut short is still red: the unfolds it never made weren't judged.
  if [ -z "$red" ]; then
    # The app's log stream died twice, or wouldn't restart (scripts/unfold-stream.sh): the runner's fault, named with
    # simctl's words, so scripts/ci-retry.py retries the place. Its own lines' verdicts above still count: a word lost
    # in them is the app's, and is the cause.
    # The app gone after an unfold (`gone` above wrote why): the device went down under it, or it exited.
    if [ -s "$out/gone.fault" ]; then red="$(head -1 "$out/gone.fault"), so the unfolds after it never ran ($begun of $planned begun)"
    elif [ -s "$out/stream.fault" ]; then red="$(head -1 "$out/stream.fault"), so the unfolds after it were never judged ($begun of $planned begun)"
    # A press DeviceHub couldn't make (`press` above wrote why): DeviceHub is broken, named, not a stall or a spread.
    elif [ -s "$out/press.fault" ]; then red="$(head -1 "$out/press.fault"), so the unfolds after it never ran ($begun of $planned begun)"
    elif [ "$failed" = 1 ]; then red="a launch failed, so the unfolds after it never ran ($begun of $planned begun)"
    elif [ "$stalled" = 1 ]; then red="a DeviceHub press stalled twice, so the unfolds after it never ran ($begun of $planned begun)"
    elif [ "$out_of_time" = 1 ]; then red="the unfolds stopped for time with $begun of $planned begun"
    elif [ -z "$spreads" ]; then
      red="no unfold reached a spread ($begun of $planned begun)"
      # The presses answered but the device never opened (0.66 at d56af9f7: 9 presses answered 0, its inner display
      # black, and every layout input the app had said "fold none").
      local inputs
      inputs="$(grep -c "layout input" "$log" || true)"
      if [ "${inputs:-0}" -gt 0 ] && ! grep -q "layout input .* fold (" "$log"; then
        red="$red: the app never saw the device open (none of its $inputs layout inputs had a fold), so the presses didn't reach the device"
      fi
    fi
  fi
  [ -n "$red" ] || return 0
  echo "::error::$red"
  # A failed launch printed the device's state when it failed; after it the app is rightly not running.
  if [ -n "$udid" ] && [ "$failed" != 1 ]; then state "$out" "$udid" end; fi
  return 1
}

press() {
  local status="$1" control="$2" out="$3" cause=""
  case "$status" in
    0) echo "$control" >> "$out/pressed.controls"; return 0 ;;
    1) cause="DeviceHub wasn't running" ;;
    2) if grep -qxF -- "$control" "$out/pressed.controls" 2>/dev/null; then
         cause="DeviceHub lost its \"$control\" control, which this place had pressed before"
       else
         cause="DeviceHub has no \"$control\" control"
       fi ;;
    3) cause="this runner can't drive DeviceHub (not trusted for accessibility)" ;;
    *) echo "::warning::press $control answered status $status"; return 0 ;;
  esac
  echo "press $control: $cause" > "$out/press.fault"
  echo "::error::press $control: $cause"
  return 1
}

case "${1:-}" in
  verdicts) [ $# -ge 6 ] || { echo "usage: $0 verdicts OUT PLANNED FAILED STALLED OUT_OF_TIME [UDID]" >&2; exit 2; }
    shift; verdicts "$@" ;;
  state) [ $# -eq 4 ] || { echo "usage: $0 state OUT UDID launch|end" >&2; exit 2; }
    shift; state "$@"; exit 0 ;;
  gone) [ $# -eq 4 ] || { echo "usage: $0 gone OUT UDID WHERE" >&2; exit 2; }
    shift; gone "$@"; exit 0 ;;
  exited) [ $# -eq 3 ] || { echo "usage: $0 exited OUT UDID" >&2; exit 2; }
    shift; exited "$@"; exit 0 ;;
  why) shift; for f in "$@"; do why_ips "$f"; done; exit 0 ;;
  press) [ $# -eq 4 ] || { echo "usage: $0 press STATUS CONTROL OUT" >&2; exit 2; }
    shift; press "$@" ;;
  *) echo "usage: $0 verdicts|state|gone|exited|why|press ..." >&2; exit 2 ;;
esac
