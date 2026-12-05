#!/usr/bin/env bash
# Offline test of scripts/unfold-verdicts.sh against made-up logs and a fake xcrun: no simulator.
#   bash scripts/test-unfold-verdicts.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
mkdir -p "$work/bin"
fails=0

# Fake xcrun: `simctl list devices` prints $FAKE_DEVICE; `simctl spawn <udid> launchctl list` prints $FAKE_LAUNCHCTL;
# `simctl spawn <udid> log show ...` prints $FAKE_RB (runningboardd's lines).
cat > "$work/bin/xcrun" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "simctl list devices") printf '%s\n' "-- iOS 27.1 --" "$FAKE_DEVICE" ;;
  "simctl spawn "*" launchctl list") printf 'PID\tStatus\tLabel\n%s\n' "$FAKE_LAUNCHCTL" ;;
  "simctl spawn "*" log show "*) printf '%s\n' "${FAKE_RB:-}" ;;
  *) echo "fake xcrun: unexpected: $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$work/bin/xcrun"
UDID=71320F24-DA74-4CFB-936B-C518751BD5C7

L() { echo "2026-11-30 $1 Df Gatefold[8572:88f4] [bot.ouro.gatefold:reader] $2"; }
# A place: NAME, then reader.log's lines on stdin; marks.log gets $MARKS (lines) when set.
place() {
  mkdir -p "$work/$1"; cat > "$work/$1/reader.log"; printf '%s' "${MARKS:-}" > "$work/$1/marks.log"
}
# verdicts NAME PLANNED FAILED STALLED OUT_OF_TIME: runs the verdicts on that place, output in out, code in code.
verdicts() {
  name="$1"; shift
  PATH="$work/bin:$PATH" FAKE_DEVICE="${DEVICE-    Fold (${UDID}) (Booted)}" \
    FAKE_LAUNCHCTL="${LAUNCHCTL-123	0	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]}" \
    bash "$here/unfold-verdicts.sh" verdicts "$work/$name" "$@" "$UDID" > "$work/$name/out" 2>&1
  echo $? > "$work/$name/code"
}
state() {  # state NAME WHEN: the device's state for that place
  PATH="$work/bin:$PATH" FAKE_DEVICE="${DEVICE-    Fold (${UDID}) (Booted)}" \
    FAKE_LAUNCHCTL="${LAUNCHCTL-123	0	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]}" \
    bash "$here/unfold-verdicts.sh" state "$work/$1" "$UDID" "$2" > "$work/$1/out" 2>&1
  echo $? > "$work/$1/code"
}
expect() {  # expect NAME WHAT ACTUAL WANTED
  if [ "$3" = "$4" ]; then echo "ok   $1: $2"
  else echo "FAIL $1: $2: got [$3], wanted [$4]"; fails=$((fails + 1)); fi
}
says() { grep -cF -- "$2" "$work/$1/out" | tr -d ' '; }  # how many output lines of NAME hold the text

# 1. Every unfold judged, his words kept: green, with the counts.
place green <<EOF
$(L 22:46:02.328 "layout input 466.000000x678.000000 fold none hinge closed")
$(L 22:47:05.100 "layout input 951.000000x669.000000 fold (455.5, 0.0, 40.0, 669.0) active false hinge open")
$(L 22:47:48.507 "reflow check (restore): anchor-visible 2 columns 2 his words at 0 of 1199 characters on screen")
$(L 22:48:15.362 "reflow check (restore): anchor-visible 4 columns 1 his words at 364 of 694 characters on screen")
EOF
verdicts green 6 0 0 0
expect green "exit code" "$(cat "$work/green/code")" 0
expect green "counts the spread's verdict" "$(says green "1 anchor-visible")" 1
expect green "no error" "$(says green "::error::")" 0

# 2. 0.66 at d56af9f7: no verdict at all, nothing flagged. It used to end silently at the count (bash -e and pipefail);
# now it says no unfold reached a spread, and that the app never saw the device open.
MARKS="UNFOLD place 0.66 round 1 (at 22:46:43, load unread, free unread)
" place silent <<EOF
$(L 22:46:01.452 "layout input 0.000000x0.000000 fold none hinge none")
$(L 22:46:02.328 "layout input 466.000000x678.000000 fold none hinge closed")
$(L 22:46:41.417 "pages: counted 16 of 16 chapters with 6 counters in 20369 ms")
EOF
verdicts silent 6 0 0 0
expect silent "exit code" "$(cat "$work/silent/code")" 1
expect silent "names the cause" "$(says silent "::error::no unfold reached a spread")" 1
expect silent "says the device never opened" "$(says silent "the app never saw the device open (none of its 2 layout inputs had a fold)")" 1
expect silent "prints the device" "$(says silent "device: Booted; Gatefold running (pid 123)")" 1

# 2b. The device opened but no verdict came: red, without the claim that the presses didn't reach it.
place opened <<EOF
$(L 22:47:05.100 "layout input 951.000000x669.000000 fold (455.5, 0.0, 40.0, 669.0) active false hinge open")
EOF
verdicts opened 6 0 0 0
expect opened "exit code" "$(cat "$work/opened/code")" 1
expect opened "no unfold reached a spread" "$(says opened "::error::no unfold reached a spread (0 of 6 begun)")" 1
expect opened "no claim about the presses" "$(says opened "never saw the device open")" 0

# 3. 0.12 at a06546c7: the first launch failed, nothing begun, an empty log. Red, and it says so.
MARKS="" place nolaunch < /dev/null
verdicts nolaunch 6 1 0 0
expect nolaunch "exit code" "$(cat "$work/nolaunch/code")" 1
expect nolaunch "names the launch" "$(says nolaunch "::error::a launch failed, so the unfolds after it never ran (0 of 6 begun)")" 1
expect nolaunch "no device line after a launch's own" "$(says nolaunch "device:")" 0

# 4. A lost word is red, whatever else passed.
place lost <<EOF
$(L 22:47:48.507 "reflow check (restore): anchor-visible 2 columns 2 his words")
$(L 22:48:48.507 "reflow check (restore): anchor-lost 4 columns 2 his words")
EOF
verdicts lost 6 0 0 0
expect lost "exit code" "$(cat "$work/lost/code")" 1
expect lost "names it" "$(says lost "::error::a posture change lost the reader's words")" 1

# 4b. A restore that called the spread placed with the scroll view off his words is red, its words check aside.
place offscreen <<EOF
$(L 22:47:48.500 "restore: the scroll view shows his words' spread false (his words at 0.8, the scroll view at 23775 of 30432 pt)")
$(L 22:47:48.507 "reflow check (restore): anchor-visible 2 columns 2 his words")
EOF
verdicts offscreen 6 0 0 0
expect offscreen "exit code" "$(cat "$work/offscreen/code")" 1
expect offscreen "names it" "$(says offscreen "::error::a restore called the spread placed with the screen off his words")" 1

# 5. A check that read no words is red; a wordless place only warns.
place unread <<EOF
$(L 22:47:48.507 "reflow check (restore): anchor-unread 2 columns 2")
EOF
verdicts unread 6 0 0 0
expect unread "exit code" "$(cat "$work/unread/code")" 1
place wordless <<EOF
$(L 22:47:48.507 "reflow check (restore): anchor-wordless 2 columns 2")
EOF
verdicts wordless 6 0 0 0
expect wordless "exit code" "$(cat "$work/wordless/code")" 0
expect wordless "warns" "$(says wordless "::warning::a posture change came while his place had no words")" 1

# 6. A main-thread hold of a minute or more is named; a short one isn't.
place held <<EOF
$(L 22:47:48.507 "reflow check (restore): anchor-visible 2 columns 2 his words")
$(L 22:47:50.000 "main: held 61000 ms")
$(L 22:47:59.000 "main: held 3000 ms")
EOF
verdicts held 6 0 0 0
expect held "exit code" "$(cat "$work/held/code")" 0
expect held "one warning" "$(says held "::warning::the app's main thread was held 61 s")" 1

# 7. Stalled and out of time stay red after their verdicts print.
place stalled <<EOF
$(L 22:47:48.507 "reflow check (restore): anchor-visible 2 columns 2 his words")
EOF
verdicts stalled 6 0 1 0
expect stalled "exit code" "$(cat "$work/stalled/code")" 1
expect stalled "names it" "$(says stalled "::error::a DeviceHub press stalled twice")" 1
verdicts stalled 6 0 0 1
expect stalled "out of time" "$(says stalled "::error::the unfolds stopped for time")" 1

# 8. A failed launch's state: the simulator shut down (0.12, "Unable to lookup in current state: Shutdown").
place shutdown < /dev/null
echo "Unable to lookup in current state: Shutdown" > "$work/shutdown/launch.err"
DEVICE="    Fold (${UDID}) (Shutdown)" state shutdown launch
expect shutdown "names it" "$(says shutdown "the simulator had shut down")" 1
expect shutdown "exit code" "$(cat "$work/shutdown/code")" 0

# 9. A failed launch's state: SpringBoard crashed (0.31 at 6954efb7).
place springboard < /dev/null
echo 'The request to terminate "bot.ouro.gatefold" failed. The system shell (SpringBoard:2809) probably crashed.' > "$work/springboard/launch.err"
LAUNCHCTL="-	0	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]" state springboard launch
expect springboard "names it" "$(says springboard "the simulator's system shell (SpringBoard) crashed")" 1
expect springboard "no crash claim at a launch" "$(says springboard "exited unexpectedly")" 0

# 10. At the end of a red step, an app that isn't running exited by itself: the step never ends it.
place gone < /dev/null
LAUNCHCTL="-	-9	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]" state gone end
expect gone "names it" "$(says gone "app exited unexpectedly (crash or jetsam), last exit -9")" 1

# 11. No Gatefold entry at all, and a device the listing doesn't show: said, not guessed.
place unknown < /dev/null
DEVICE="" LAUNCHCTL="" state unknown end
expect unknown "device unknown" "$(says unknown "device: not listed")" 1
expect unknown "exit code" "$(cat "$work/unknown/code")" 0

# 12. The app's log stream died twice (scripts/unfold-stream.sh wrote stream.fault): a runner fault, named with the
# crash's signature and the unfolds begun, so scripts/ci-retry.py retries the place. 0.83 at 141f5565 (job 142687060666)
# said "no unfold reached a spread" with the app at a spread: simctl's log stream had aborted.
MARKS="UNFOLD place 0.83 round 1 (at 14:13:54, load unread, free unread)
UNFOLD place 0.83 round 2 (at 14:15:14, load unread, free unread)
" place streamdied <<EOF
$(L 14:13:58.100 "reflow check (restore): anchor-visible 2 columns 2 his words at 0 of 1199 characters on screen")
EOF
echo "the app's log stream died a second time (simctl abort: Invalid parameter not satisfying: devicePair)" > "$work/streamdied/stream.fault"
verdicts streamdied 6 0 0 0
expect streamdied "exit code" "$(cat "$work/streamdied/code")" 1
expect streamdied "names the fault, its signature and the unfolds begun" "$(says streamdied "::error::the app's log stream died a second time (simctl abort: Invalid parameter not satisfying: devicePair), so the unfolds after it were never judged (2 of 6 begun)")" 1
expect streamdied "one error" "$(says streamdied "::error::")" 1

# 13. A verdict that lost his words, from the lines the stream did give, stays the cause: that is the app's.
place streamlost <<EOF
$(L 14:13:58.100 "reflow check (restore): anchor-lost 2 columns 2")
EOF
echo "the app's log stream died a second time (simctl abort: Invalid parameter not satisfying: devicePair)" > "$work/streamlost/stream.fault"
verdicts streamlost 6 0 0 0
expect streamlost "the app's failure is the cause" "$(says streamlost "::error::a posture change lost the reader's words")" 1
expect streamlost "not called the stream's" "$(says streamlost "log stream died")" 0

# 14. A press DeviceHub can't make (.github/scripts/duo/devicehub.swift's exits: 1 no DeviceHub process, 2 no such
# control, 3 not trusted for accessibility) is a broken DeviceHub: red, with the cause by name. Until now the press only
# warned ("press Closed answered status 2") and the place went on to fail for something else, or for nothing named.
press() {  # press NAME STATUS CONTROL: the press's answer classified for that place, output in out, code in code
  mkdir -p "$work/$1"
  bash "$here/unfold-verdicts.sh" press "$2" "$3" "$work/$1" > "$work/$1/out" 2>&1
  echo $? > "$work/$1/code"
}
press pressed 0 Closed
expect pressed "a press that answered: no fault" "$(cat "$work/pressed/code")$(says pressed "::")" 00
expect pressed "no fault file" "$([ -e "$work/pressed/press.fault" ] && echo yes || echo no)" no
press refused 4 Open
expect refused "a press DeviceHub refused: a warning, as before" "$(cat "$work/refused/code")$(says refused "::warning::press Open answered status 4")" 01
for case in "1 nohub Closed DeviceHub wasn't running" "2 nocontrol Closed DeviceHub has no \"Closed\" control" \
            "3 untrusted Open this runner can't drive DeviceHub (not trusted for accessibility)"; do
  set -- $case; status="$1" name="$2" control="$3"; shift 3; want="$*"
  press "$name" "$status" "$control"
  expect "$name" "status $status fails the press" "$(cat "$work/$name/code")" 1
  expect "$name" "names the cause as an error" "$(says "$name" "::error::press $control: $want")" 1
  expect "$name" "and writes it for the verdict" "$(head -1 "$work/$name/press.fault" 2>/dev/null)" "press $control: $want"
done
# The verdict names it, with the unfolds begun, ahead of anything the cut-short log would otherwise say.
MARKS=$'one\n' place nocontrol < /dev/null
verdicts nocontrol 6 0 0 0
expect nocontrol "exit code" "$(cat "$work/nocontrol/code")" 1
expect nocontrol "the verdict is the press's cause" "$(says nocontrol "::error::press Closed: DeviceHub has no \"Closed\" control, so the unfolds after it never ran (1 of 6 begun)")" 1
expect nocontrol "one error" "$(says nocontrol "::error::")" 1

# 15. A control DeviceHub had, then lost: main's run 47040260751, 0.31 (job 144040931322) pressed Open at 05:52:07,
# 05:52:51, 05:53:20 and 05:54:22, each answered 0; at the early unfold (05:55:55) the press found no "Open" control and
# the place was red, "press Open: DeviceHub has no "Open" control, so the unfolds after it never ran (5 of 6 begun)", not
# retried. A control this place pressed before and then lost is DeviceHub's or the runner's doing, so the cause says so,
# in the words scripts/ci-retry.py retries once. A control never pressed before keeps the old words: our own tooling
# may be looking for the wrong thing, so it stays red.
press lost 0 Closed; press lost 0 Open; press lost 0 Closed; press lost 0 Open; press lost 0 Closed
press lost 2 Open
expect lost "a lost control fails the press" "$(cat "$work/lost/code")" 1
expect lost "names it as lost, pressed earlier" \
  "$(says lost '::error::press Open: DeviceHub lost its "Open" control, which this place had pressed before')" 1
MARKS=$'one\ntwo\nthree\nfour\nfive\n' place lost < /dev/null
verdicts lost 6 0 0 0
expect lost "the verdict carries it" \
  "$(says lost '::error::press Open: DeviceHub lost its "Open" control, which this place had pressed before, so the unfolds after it never ran (5 of 6 begun)')" 1
press never 0 Closed
press never 2 "Partially Open"
expect never "a control this place never pressed keeps the old words" \
  "$(says never '::error::press Partially Open: DeviceHub has no "Partially Open" control')" 1
# DeviceHub's whole window, once, when a press can't find its control (.github/scripts/duo/devicehub.swift `press`).
hub_swift="$here/../.github/scripts/duo/devicehub.swift"
expect lost "a press that finds no control prints DeviceHub's tree" \
  "$(awk '/guard let e = find\(root, query\)/ { on = 1 } on && /printTree\(/ { n++ } on && /exit\(2\)/ { exit } END { print n + 0 }' "$hub_swift")" 1

# 16. The app gone after an unfold (main's run 46964257648, 0.66 at d6ee738a): the simulator's launch host crashed at
# 21:04:20, the app's log ended at 21:04:11 with no exit line, no Gatefold crash report, and the step's next screenshot
# hung until the step's 65-min limit. `gone` names it: the device's state, each Gatefold, SpringBoard or SimLaunchHost
# report since the job started by its exception and termination only (never its frames), runningboardd's last words on
# the app, and the cause for the verdict. SimLaunchHost crashed with no Gatefold or SpringBoard report: the runner's
# fault, in the words scripts/ci-retry.py retries once.
ips() {  # ips DIR NAME EXCEPTION_JSON TERMINATION_JSON: a crash report as macOS writes it, with a frame that must not print
  mkdir -p "$1"
  printf '%s\n%s\n' "{\"app_name\":\"${2%%-*}\",\"timestamp\":\"2026-12-02 21:04:20.00 +0000\",\"bug_type\":\"309\"}" \
    "{\"exception\":$3,\"termination\":$4,\"threads\":[{\"frames\":[{\"symbol\":\"secretFrameSymbol\"}]}],\"asi\":{\"x\":[\"his words\"]}}" > "$1/$2"
}
gone() {  # gone NAME WHERE: the app found gone in that place, output in out, code in code
  PATH="$work/bin:$PATH" HOME="$work/$1/home" FAKE_DEVICE="${DEVICE-    Fold (${UDID}) (Booted)}" \
    FAKE_LAUNCHCTL="${LAUNCHCTL-123	0	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]}" \
    bash "$here/unfold-verdicts.sh" gone "$work/$1" "$UDID" "$2" > "$work/$1/out" 2>&1
  echo $? > "$work/$1/code"
}
reports() { echo "$work/$1/home/Library/Logs/DiagnosticReports"; }
since() { touch -t 202001010000 "$work/$1/.since"; }
MARKS=$'one\ntwo\nthree\nfour\nfive\n' place launchhost < /dev/null
since launchhost
ips "$(reports launchhost)" SimLaunchHost.arm64-2026-12-02-210420.ips '{"type":"EXC_CRASH","signal":"SIGABRT"}' \
  '{"namespace":"SIGNAL","code":6,"indicator":"Abort trap: 6","byProc":"SimLaunchHost.arm64"}'
ips "$(reports launchhost)" activitysharingd-2026-12-02-210422.ips '{"type":"EXC_CRASH","signal":"SIGKILL"}' '{"namespace":"SIGNAL","code":9}'
touch -t 201901010000 "$(reports launchhost)/SimLaunchHost.arm64-2019-01-01-000000.ips"
DEVICE="    Fold (${UDID}) (Shutdown)" LAUNCHCTL="" gone launchhost "the early unfold at 0.66"
expect launchhost "never fails" "$(cat "$work/launchhost/code")" 0
expect launchhost "the device's state" "$(says launchhost "device: Shutdown; no Gatefold in launchctl; the simulator had shut down")" 1
expect launchhost "SimLaunchHost's exception and termination" "$(says launchhost "crash report: SimLaunchHost.arm64-2026-12-02-210420.ips: exception EXC_CRASH (SIGABRT); termination SIGNAL 6 (Abort trap: 6) by SimLaunchHost.arm64")" 1
expect launchhost "only the reports since the job started" "$(says launchhost "2019-01-01")" 0
expect launchhost "not the simulator's other daemons" "$(says launchhost "activitysharingd")" 0
expect launchhost "never a frame or the report's text" "$(says launchhost "secretFrameSymbol")$(says launchhost "his words")" 00
expect launchhost "the cause, for the verdict" "$(cat "$work/launchhost/gone.fault")" "the simulator's launch host (SimLaunchHost) crashed under the app after the early unfold at 0.66"
verdicts launchhost 6 0 0 0
expect launchhost "the verdict, in the words ci-retry.py retries" "$(says launchhost "::error::the simulator's launch host (SimLaunchHost) crashed under the app after the early unfold at 0.66, so the unfolds after it never ran (5 of 6 begun)")" 1
expect launchhost "one error" "$(says launchhost "::error::")" 1

# 17. A Gatefold crash report beside SimLaunchHost's: the app's crash, red, with its exception and termination.
MARKS=$'one\n' place appcrash < /dev/null
since appcrash
ips "$(reports appcrash)" SimLaunchHost.arm64-2026-12-02-210420.ips '{"type":"EXC_CRASH","signal":"SIGABRT"}' '{"namespace":"SIGNAL","code":6}'
ips "$(reports appcrash)" Gatefold-2026-12-02-210419.ips '{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV","subtype":"KERN_INVALID_ADDRESS at 0x0000000000000010"}' \
  '{"namespace":"SIGNAL","code":11,"indicator":"Segmentation fault: 11","byProc":"exc handler"}'
LAUNCHCTL="-	-11	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]" gone appcrash "unfold 1 at 0.66"
expect appcrash "Gatefold's exception and termination" "$(says appcrash "crash report: Gatefold-2026-12-02-210419.ips: exception EXC_BAD_ACCESS (SIGSEGV), KERN_INVALID_ADDRESS at 0x0000000000000010; termination SIGNAL 11 (Segmentation fault: 11) by exc handler")" 1
expect appcrash "the app's own exit" "$(says appcrash "the app exited unexpectedly (crash or jetsam), last exit -11")" 1
expect appcrash "the app's, not the runner's" "$(cat "$work/appcrash/gone.fault")" "the app was gone after unfold 1 at 0.66"

# 18. No report at all, the device up: runningboardd's last words on the app say why (a jetsam would show here).
MARKS=$'one\n' place jetsam < /dev/null
since jetsam
FAKE_RB="2026-12-02 21:04:12.1 Df runningboardd[77:1a] [app<application.bot.ouro.gatefold.1>:21460] Terminating with context: <RBSTerminateContext| domain:15 code:0xDEAD10CC explanation:jetsam per-process-limit>
2026-12-02 21:04:12.2 Df runningboardd[77:1a] [app<application.bot.ouro.gatefold.1>:21460] is now visible" \
  LAUNCHCTL="-	-9	UIKitApplication:bot.ouro.gatefold[3f2a][rb-legacy]" gone jetsam "the half open at 0.66"
expect jetsam "runningboardd's termination line" "$(says jetsam "runningboardd: 2026-12-02 21:04:12.1 Df runningboardd[77:1a] [app<application.bot.ouro.gatefold.1>:21460] Terminating with context")" 1
expect jetsam "not its other lines" "$(says jetsam "is now visible")" 0
expect jetsam "no reports said so" "$(says jetsam "no Gatefold, SpringBoard or SimLaunchHost crash report since the job started")" 1
expect jetsam "red, the app's" "$(cat "$work/jetsam/gone.fault")" "the app was gone after the half open at 0.66"

# 19. `exited` prints the same, for a stall's dump, and writes no cause: a stall keeps its own.
MARKS="" place stalldump < /dev/null
since stalldump
PATH="$work/bin:$PATH" HOME="$work/stalldump/home" FAKE_DEVICE="    Fold (${UDID}) (Booted)" FAKE_LAUNCHCTL="" \
  bash "$here/unfold-verdicts.sh" exited "$work/stalldump" "$UDID" > "$work/stalldump/out" 2>&1
expect stalldump "the device's state" "$(says stalldump "device: Booted; no Gatefold in launchctl")" 1
expect stalldump "no cause written" "$([ -e "$work/stalldump/gone.fault" ] && echo yes || echo no)" no

# 15. The DeviceHub step: no place compiles the helper when its cache has it, no fixed sleeps, and a wait on the
# control the unfolds press first, capped at the 20 s it replaces. Main's runs 46831022123 to 46847953337: the step took
# 88 to 216 s, on every place's critical path (the build had landed: its wait took 2 to 7 s).
wf="$here/../.github/workflows/real-unfold-place.yml"
step="$(awk '/- name: Open DeviceHub/ { on = 1; next } on && /^      - / { exit } on' "$wf")"
expect devicehub "no fixed sleep before or after the open" "$(printf '%s\n' "$step" | grep -cE '^ *sleep (20|30)$' | tr -d ' ')" 0
expect devicehub "waits for the Closed control, capped at 20 s" "$(printf '%s\n' "$step" | grep -c 'has Closed' | tr -d ' ')$(printf '%s\n' "$step" | grep -c 'wait_s=20' | tr -d ' ')" 11
expect devicehub "one bootstatus at most" "$(printf '%s\n' "$step" | grep -c 'simctl bootstatus' | tr -d ' ')" 1
# The helper is compiled in Build for testing, on a Mac with nothing else running, and kept in the cache there; a place
# only restores it, so no place compiles it, the first run on a new source included. A place that still misses compiles
# it as a fallback, and its marks say so, so a miss shows instead of hiding.
app="$here/../.github/workflows/app.yml"
build="$(awk '/^  build:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$app")"
key="$(grep -E "^ +key: devicehub-" "$wf")"
expect devicehub "the helper's cache is keyed on its source and Xcode" "$(printf '%s\n' "$key" | grep -c "hashFiles('.github/scripts/duo/devicehub.swift')" | tr -d ' ')$(printf '%s\n' "$key" | grep -c 'env.GATEFOLD_XCODE_ID' | tr -d ' ')" 11
expect devicehub "the build restores it with the place's key" "$(printf '%s\n' "$build" | grep -cxF -- "$key" | tr -d ' ')" 1
expect devicehub "the build compiles it on a miss" "$(printf '%s\n' "$build" | grep -c 'swiftc -Onone .github/scripts/duo/devicehub.swift' | tr -d ' ')$(printf '%s\n' "$build" | grep -cE "if: .*steps.hubcache.outputs.cache-hit != 'true'" | tr -d ' ')" 12
expect devicehub "and saves it there" "$(printf '%s\n' "$build" | grep -c 'uses: actions/cache/save@v4' | tr -d ' ')" 1
expect devicehub "a place only restores it" "$(grep -c 'uses: actions/cache/restore@v4' "$wf" | tr -d ' ')$(grep -c 'actions/cache/save' "$wf" | tr -d ' ')" 10
expect devicehub "a place compiles only on a miss" "$(grep -cE "if: steps.hubcache.outputs.cache-hit != 'true'" "$wf" | tr -d ' ')" 1
expect devicehub "and its marks say so" "$(grep -c 'helper=", helper compiled here"' "$wf" | tr -d ' ')" 1
expect devicehub "the unfold step's presses go through the classifier" "$(grep -c 'unfold-verdicts.sh press "$status" "$1" "$out"' "$wf" | tr -d ' ')" 1
expect devicehub "each mark carries the kernel's memory pressure" "$(grep -c 'sysctl -n kern.memorystatus_vm_pressure_level' "$wf" | tr -d ' ')$(grep -c 'pressure ${pressure:-unread}' "$wf" | tr -d ' ')" 11
expect devicehub "devicehub.swift answers has" "$(grep -c 'case "has":' "$here/../.github/scripts/duo/devicehub.swift" | tr -d ' ')" 1
# The wait and the press agree: #919's run 46877190257 waited the full 20 s on 3 of 5 places (one `has` hung past 10 s
# on 0.12, 0.31 and 0.83), yet every first press found Closed and 0.66's dump listed it 7 s after the wait gave up.
# has and press now share one lookup, which visits each element once (DeviceHub's application element lists itself
# among its children), and the place asks once, the helper polling until Closed shows or wait_s is up.
hubsrc="$here/../.github/scripts/duo/devicehub.swift"
expect devicehub "the place asks once, with its deadline" "$(printf '%s\n' "$step" | grep -c 'has Closed "$wait_s"' | tr -d ' ')$(printf '%s\n' "$step" | grep -cE '^ *(while|until) ' | tr -d ' ')" 10
expect devicehub "has and press share one lookup" "$(grep -c 'find(root, query)' "$hubsrc" | tr -d ' ')$(grep -cE 'all\.(first|contains)\(where' "$hubsrc" | tr -d ' ')" 20
expect devicehub "which visits each element once" "$(grep -c 'seen.insert(e).inserted' "$hubsrc" | tr -d ' ')" 1
expect devicehub "and gives up on a call after 1 s" "$(grep -c 'AXUIElementSetMessagingTimeout(root, 1.0)' "$hubsrc" | tr -d ' ')" 1
expect devicehub "has asks again until its time is up" "$(awk '/case "has":/ { on = 1 } on && /case "press":/ { exit } on' "$hubsrc" | grep -cE 'while find\(root, query\) == nil|now\(\) < deadline' | tr -d ' ')" 2

# Every screenshot in the unfold step has 30 s, then the app must still be running (main's run 46964257648: one hung
# 61 min after the simulator went down under it), and the stall dumps say why the app is gone.
unfold="$(awk '/- name: Unfold with a book open/ { on = 1; next } on && /^      - / { exit } on' "$wf")"
expect shots "every screenshot is capped at 30 s" "$(printf '%s\n' "$unfold" | grep -c 'simctl io' | tr -d ' ')" "$(printf '%s\n' "$unfold" | grep -c "alarm shift; exec @ARGV' 30 xcrun simctl io" | tr -d ' ')"
expect shots "the three shots go through shot()" "$(printf '%s\n' "$unfold" | grep -cE '^ +shot "' | tr -d ' ')" 3
expect shots "shot() checks the app is alive" "$(printf '%s\n' "$unfold" | awk '/^ +shot\(\) \{/ { on = 1 } on && /alive / { print; exit }' | grep -c alive | tr -d ' ')" 1
expect shots "no dump says only 'no process'" "$(grep -c 'else echo "Gatefold: no process"; fi' "$wf" | tr -d ' ')" 0
expect shots "both dumps say why" "$(grep -c 'unfold-verdicts.sh exited' "$wf" | tr -d ' ')" 2
expect shots "the crash list keeps each report's why" "$(grep -c 'unfold-verdicts.sh why' "$wf" | tr -d ' ')$(grep -c 'unfold/crash-why.txt' "$wf" | tr -d ' ')" 12

echo "$fails failed"
[ "$fails" = 0 ]
