#!/usr/bin/env bash
# Offline test of scripts/gh-watch-run.sh against a fake gh, a fake clock and a fake sleep: no GitHub, no waiting.
#   bash scripts/test-gh-watch-run.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
mkdir -p "$work/bin"
fails=0

cat > "$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
# Fake gh. Logs each call to $FAKE/calls. `run view` answers with line N of $FAKE/answers on its Nth call:
# "403" is a rate limit, "403s" a secondary rate limit, "502" a server error, anything else "<status> <conclusion>".
echo "$*" >> "$FAKE/calls"
case "$1 $2" in
  "run view")
    n=$(( $(cat "$FAKE/views" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE/views"
    answer=$(sed -n "${n}p" "$FAKE/answers")
    case "$answer" in
      403) echo "HTTP 403: API rate limit exceeded for user ID 1. (https://api.github.com/graphql)" >&2; exit 1 ;;
      403s) echo "HTTP 403: You have exceeded a secondary rate limit. Please wait a few minutes before you try again." >&2; exit 1 ;;
      502) echo "HTTP 502: Bad Gateway (https://api.github.com/repos/o/r/actions/runs/1)" >&2; exit 1 ;;
      "") echo "fake gh: no answer $n" >&2; exit 1 ;;
      *) echo "$answer" ;;
    esac ;;
  "api rate_limit") echo "$FAKE_RESET" ;;
  *) echo "fake gh: unexpected call: $*" >&2; exit 1 ;;
esac
FAKE
# Fake sleep: logs its seconds and moves the fake clock on by them.
cat > "$work/bin/fake-sleep" <<'FAKE'
#!/usr/bin/env bash
echo "$1" >> "$FAKE/sleeps"
echo $(( $(cat "$FAKE/now") + $1 )) > "$FAKE/now"
FAKE
cat > "$work/bin/fake-now" <<'FAKE'
#!/usr/bin/env bash
cat "$FAKE/now"
FAKE
chmod +x "$work/bin/"*

# watch NAME ANSWERS... -- ARGS...: runs the watcher on a fresh fake with those `run view` answers.
watch() {
  name="$1"; shift
  FAKE="$work/$name"; mkdir -p "$FAKE"; : > "$FAKE/answers"; : > "$FAKE/calls"; : > "$FAKE/sleeps"
  echo 1000000 > "$FAKE/now"
  while [ "$1" != "--" ]; do echo "$1" >> "$FAKE/answers"; shift; done; shift
  FAKE="$FAKE" FAKE_RESET="${RESET:-0}" PATH="$work/bin:$PATH" GH_WATCH_SLEEP=fake-sleep GH_WATCH_NOW=fake-now \
    bash "$here/gh-watch-run.sh" "$@" > "$FAKE/out" 2> "$FAKE/err"
  echo $? > "$FAKE/code"
}
expect() {  # expect NAME WHAT ACTUAL WANTED
  if [ "$3" = "$4" ]; then echo "ok   $1: $2"
  else echo "FAIL $1: $2: got [$3], wanted [$4]"; fails=$((fails + 1)); fi
}
calls() { grep -c "$2" "$work/$1/calls" | tr -d ' '; }
lines() { wc -l < "$work/$1/$2" | tr -d ' '; }
sleeps() { tr '\n' ' ' < "$work/$1/sleeps" | sed 's/ $//'; }

# 1. A run that finishes green: one cheap status call per poll, 180 s apart, nothing else read.
watch green "queued " "in_progress " "completed success" -- 42 --repo o/r
expect green "exit code" "$(cat "$work/green/code")" 0
expect green "status calls" "$(calls green 'run view 42 --repo o/r --json status,conclusion')" 3
expect green "no other calls" "$(lines green calls)" 3
expect green "sleeps" "$(sleeps green)" "180 180"
expect green "one line per change" "$(lines green out)" 3
expect green "last line" "$(tail -1 "$work/green/out" | cut -d' ' -f2-)" "run 42: completed success"

# 2. A status that doesn't change prints nothing; a red run exits 1.
watch red "in_progress " "in_progress " "in_progress " "completed failure" -- 43 --repo o/r
expect red "exit code" "$(cat "$work/red/code")" 1
expect red "lines" "$(lines red out)" 2
expect red "status calls" "$(calls red 'run view')" 4

# 3. A cancelled run is not green.
watch cancelled "completed cancelled" -- 44 --repo o/r
expect cancelled "exit code" "$(cat "$work/cancelled/code")" 1
expect cancelled "no sleep after the end" "$(lines cancelled sleeps)" 0

# 4. --until change stops at the first change from the status first seen, finished or not.
watch change "queued " "queued " "in_progress " "completed success" -- 45 --repo o/r --until change
expect change "exit code" "$(cat "$work/change/code")" 0
expect change "status calls" "$(calls change 'run view')" 3
expect change "last line" "$(tail -1 "$work/change/out" | cut -d' ' -f2-)" "run 45: in_progress"

# 5. --every below 180 s is refused before any call.
watch fast "completed success" -- 46 --repo o/r --every 60
expect fast "exit code" "$(cat "$work/fast/code")" 2
expect fast "no calls" "$(lines fast calls)" 0
expect fast "says why" "$(grep -c '180' "$work/fast/err" | tr -d ' ')" 1

# 6. --every above 180 s is kept.
watch slow "queued " "completed success" -- 47 --repo o/r --every 300
expect slow "sleeps" "$(sleeps slow)" "300"

# 7. A rate limit: read the core reset once and sleep until 10 s past it, then carry on.
RESET=1000600 watch limited "queued " 403 "completed success" -- 48 --repo o/r
expect limited "exit code" "$(cat "$work/limited/code")" 0
expect limited "one reset read" "$(calls limited 'api rate_limit --jq .resources.core.reset')" 1
expect limited "sleeps" "$(sleeps limited)" "180 430 180"
expect limited "says until when" "$(grep -c 'rate limit' "$work/limited/err" | tr -d ' ')" 1

# 8. A secondary limit whose core reset is already past still waits 60 s, not 0.
RESET=999000 watch secondary "queued " 403s "completed success" -- 49 --repo o/r
expect secondary "exit code" "$(cat "$work/secondary/code")" 0
expect secondary "sleeps" "$(sleeps secondary)" "180 60 180"

# 9. Any other error is retried at the poll interval; five in a row give up with exit 2.
watch broken 502 502 502 502 502 "completed success" -- 50 --repo o/r
expect broken "exit code" "$(cat "$work/broken/code")" 2
expect broken "status calls" "$(calls broken 'run view')" 5
expect broken "no reset read" "$(calls broken 'api rate_limit')" 0

# 10. An error that clears resets the count.
watch blip 502 502 502 502 "queued " 502 "completed success" -- 51 --repo o/r
expect blip "exit code" "$(cat "$work/blip/code")" 0

# 11. No run id is a usage error.
watch usage "completed success" -- --repo o/r
expect usage "exit code" "$(cat "$work/usage/code")" 2
expect usage "no calls" "$(lines usage calls)" 0

echo "$fails failed"
[ "$fails" = 0 ]
