#!/usr/bin/env bash
# Watch one Actions run without spending the API: for agents and people waiting on a run.
#   scripts/gh-watch-run.sh RUN_ID [--repo OWNER/NAME] [--every SECONDS] [--until done|change]
#
# Each poll makes one call, `gh run view RUN_ID --json status,conclusion`, and polls are at least 180 s apart. Read
# the run's jobs yourself only after this reports a change. It prints a line when the status first appears and on
# every change after it, and nothing while the status holds.
#
# On a rate limit (an HTTP 403 or 429, or "rate limit" in gh's error) it reads the core limit's reset once
# (`gh api rate_limit`, which costs nothing against the limit) and sleeps until 10 s past it, at least 60 s, then
# carries on. Any other error is retried at the poll interval; five in a row end the watch.
#
# --until done (the default) waits for the run to finish: exit 0 when it ends success, skipped or neutral, 1 when it
# ends any other way (failure, cancelled, timed out). --until change exits 0 at the first status that differs from
# the first one seen. Exit 2: a usage error, or five errors in a row.
#
# On 11-30 the agents' watchers and scans spent the core API to 0 for everyone. One watcher fetched every run's jobs
# on every poll, about 480 calls an hour; this one makes 20 an hour per run.
set -uo pipefail

GH_WATCH_SLEEP="${GH_WATCH_SLEEP:-sleep}"   # the offline test passes a fake sleep and clock
GH_WATCH_NOW="${GH_WATCH_NOW:-date +%s}"
MIN_EVERY=180
MAX_ERRORS=5

usage() { echo "usage: $0 RUN_ID [--repo OWNER/NAME] [--every SECONDS (>= $MIN_EVERY)] [--until done|change]" >&2; exit 2; }

run="" repo="" every=$MIN_EVERY until="done"
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || usage; repo="$2"; shift 2 ;;
    --every) [ $# -ge 2 ] || usage; every="$2"; shift 2 ;;
    --until) [ $# -ge 2 ] || usage; until="$2"; shift 2 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) [ -z "$run" ] || usage; run="$1"; shift ;;
  esac
done
case "$run" in ""|*[!0-9]*) usage ;; esac
case "$every" in ""|*[!0-9]*) usage ;; esac
case "$until" in done|change) ;; *) usage ;; esac
if [ "$every" -lt "$MIN_EVERY" ]; then
  echo "gh-watch-run: polls are at least $MIN_EVERY s apart (got --every $every), so watchers don't spend the API" >&2
  exit 2
fi

repo_args=()
[ -n "$repo" ] && repo_args=(--repo "$repo")

stamp() { date -u +%H:%M:%SZ; }
clock() {  # an epoch second as HH:MM:SSZ, on macOS and Linux alike
  date -u -r "$1" +%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%H:%M:%SZ 2>/dev/null || echo "epoch $1"
}

sleep_out_limit() {
  local reset now wait
  reset=$(gh api rate_limit --jq .resources.core.reset 2>/dev/null)
  now=$($GH_WATCH_NOW)
  case "$reset" in ""|*[!0-9]*) wait=$every ;; *) wait=$(( reset - now + 10 )) ;; esac
  [ "$wait" -lt 60 ] && wait=60
  echo "$(stamp) gh-watch-run: rate limit; sleeping ${wait} s, until $(clock $(( now + wait )))" >&2
  $GH_WATCH_SLEEP "$wait"
}

errfile=$(mktemp "${TMPDIR:-/tmp}/gh-watch-run.XXXXXX")  # gh's last error; one small file per watch
first="" last="" errors=0
while :; do
  if answer=$(gh run view "$run" ${repo_args[@]+"${repo_args[@]}"} --json status,conclusion \
      --jq '"\(.status) \(.conclusion)"' 2> "$errfile"); then
    errors=0
    status="${answer%% *}"
    conclusion="${answer#* }"
    [ "$conclusion" = "$answer" ] && conclusion=""
    line="${status}${conclusion:+ $conclusion}"
    if [ "$line" != "$last" ]; then
      echo "$(stamp) run $run: $line"
      last="$line"
    fi
    [ -z "$first" ] && first="$line"
    if [ "$until" = change ] && [ "$line" != "$first" ]; then exit 0; fi
    if [ "$status" = completed ]; then
      case "$conclusion" in success|skipped|neutral) exit 0 ;; *) exit 1 ;; esac
    fi
    $GH_WATCH_SLEEP "$every"
  else
    err=$(cat "$errfile" 2>/dev/null)
    if printf '%s' "$err" | grep -qiE 'HTTP 403|HTTP 429|rate limit'; then
      sleep_out_limit
    else
      errors=$(( errors + 1 ))
      echo "$(stamp) gh-watch-run: error $errors of $MAX_ERRORS: $err" >&2
      [ "$errors" -ge "$MAX_ERRORS" ] && exit 2
      $GH_WATCH_SLEEP "$every"
    fi
  fi
done
