#!/bin/bash
# probe-989.sh: which state leaks from ReaderSyncTests into PlaceInvariantTests' contents jumps (gatefold#989).
# A probe branch only. Needs XCTESTRUN, DESTINATION, UDID and RUNNER_TEMP. Synthetic test data only.
B=bot.ouro.gatefold
PIT=GatefoldTests/PlaceInvariantTests
RST=GatefoldTests/ReaderSyncTests
prefs() {
  local c p
  c=$(xcrun simctl get_app_container "$UDID" $B data 2>/dev/null) || { echo "    readerPreferences: app not installed"; return; }
  p="$c/Library/Preferences/$B.plist"
  [ -f "$p" ] || { echo "    readerPreferences: no plist"; return; }
  plutil -extract readerPreferences raw -o - "$p" 2>/dev/null | base64 -d 2>/dev/null \
    | python3 -I -c 'import json,sys; print("    readerPreferences:", json.dumps(json.load(sys.stdin), sort_keys=True)[:900])' 2>/dev/null \
    || echo "    readerPreferences: none"
}
fresh() { xcrun simctl uninstall "$UDID" $B >/dev/null 2>&1; xcrun simctl uninstall "$UDID" $B.tests >/dev/null 2>&1; }
# run <label> <only-testing args...>: prints its pass/fail, its failing tests and the preferences it left. Status 1 when
# any PlaceInvariantTests contents jump failed.
run() {
  local label=$1; shift
  local log="$RUNNER_TEMP/p-$label.log" t0=$(date +%s)
  echo "== $label: before"; prefs
  xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "$DESTINATION" "$@" \
    -resultBundlePath "$RUNNER_TEMP/p-$label.xcresult" > "$log" 2>&1
  local st=$?
  echo "== $label: xcodebuild $st in $(( $(date +%s) - t0 )) s"
  grep -E 'Test run with [0-9]+ test' "$log" | tail -1 | sed 's/^/    /'
  grep -oE '✘ Test [A-Za-z0-9_]+\([^)]*\)' "$log" | sort | uniq -c | sed 's/^/    /'
  echo "== $label: after"; prefs
  grep -qE '✘ Test aContentsJump' "$log" && return 1
  [ $st -eq 0 ] && return 0
  echo "    (failed without a contents jump failing)"; return 2
}
args() { local a=(); for t in "$@"; do a+=("-only-testing:GatefoldTests/$t"); done; echo "${a[@]}"; }

fresh; run alone "-only-testing:$PIT"; alone=$?
fresh; run together "-only-testing:$PIT" "-only-testing:$RST"; together=$?
run alone-after-together "-only-testing:$PIT"; after=$?
fresh; run together-without-scroll-and-slide "-only-testing:$PIT" "-only-testing:$RST" \
  "-skip-testing:$PIT/aMoveOfHisAfterAJumpIsStillKept(how:)" "-skip-testing:$PIT/swipesRetireTheWayBackButTapsAndTheLandingDoNot()"
noscroll=$?
echo "SUMMARY alone=$alone together=$together alone-after-together=$after together-without-scroll-and-slide=$noscroll (0 pass, 1 contents jumps fail)"

[ $together -eq 1 ] || { echo "SUMMARY together did not reproduce; no bisect"; exit 0; }
left=(); while IFS= read -r t; do left+=("$t"); done < <(python3 -I scripts/probe/tests-of.py GatefoldTests/ReaderSyncTests.swift ReaderSyncTests)
step=0
while [ ${#left[@]} -gt 1 ]; do
  step=$((step + 1))
  half=$(( ${#left[@]} / 2 ))
  a=("${left[@]:0:$half}"); b=("${left[@]:$half}")
  fresh; run "bisect$step-a" "-only-testing:$PIT" $(args "${a[@]}")
  if [ $? -eq 1 ]; then left=("${a[@]}"); echo "SUMMARY bisect $step: first ${#a[@]} reproduce"; continue; fi
  fresh; run "bisect$step-b" "-only-testing:$PIT" $(args "${b[@]}")
  if [ $? -eq 1 ]; then left=("${b[@]}"); echo "SUMMARY bisect $step: last ${#b[@]} reproduce"; continue; fi
  echo "SUMMARY bisect $step: neither half alone reproduces; together they do:"; printf '    %s\n' "${left[@]}"; exit 0
done
echo "SUMMARY the one ReaderSyncTests test that breaks them: ${left[0]}"
fresh; run confirm "-only-testing:$PIT" $(args "${left[0]}")
echo "SUMMARY confirm: $?"
