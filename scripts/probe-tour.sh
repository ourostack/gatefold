#!/bin/sh
# Probe only (gatefold#1063 stage 2): a launch with no XCUITest (accessibility off) and no live log stream that opens
# three books one after another as taps would (`-GatefoldOpenTour`), each closed 2 s after its page and the next tapped
# 3 s later, with no books open behind the shelf. <n> launches. Each launch's log is read afterwards with `log show`
# into <out>/launch-<i>/reader.log: each open's tap to its first request and to its page, and the spare web view.
#   probe-tour.sh <udid> <out dir> [launches, default 3]
set -u
udid="$1"
out="$2"
n="${3:-3}"
id=bot.ouro.gatefold
mkdir -p "$out"
note() { echo "$(date -u +%T) tour: $*" >> "$out/probe.log"; }
predicate='subsystem == "bot.ouro.gatefold" OR (subsystem == "com.apple.WebKit" AND category IN {"Loading", "Process"} AND process == "Gatefold")'
xcrun simctl spawn "$udid" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool false
# Two arms: the usual order (an HTML book first), and an XHTML book first with the HTML one second.
for arm in std:gutenberg-pride-and-prejudice,gutenberg-dracula,gutenberg-frankenstein \
           xfirst:gutenberg-dracula,gutenberg-pride-and-prejudice,gutenberg-frankenstein; do
tour="${arm#*:}"
for i in $(seq 1 "$n"); do
  dir="$out/${arm%%:*}/launch-$i"
  mkdir -p "$dir"
  xcrun simctl terminate "$udid" "$id" > /dev/null 2>&1
  sleep 3
  since=$(date '+%Y-%m-%d %H:%M:%S')
  note "$i: launching"
  xcrun simctl launch "$udid" "$id" -GatefoldUITest YES -GatefoldFakeCloud YES -GatefoldSkipWelcome YES \
    -GatefoldSignedIn YES -GatefoldReset YES -GatefoldDownloadAll YES -GatefoldNoWarmReaders YES \
    -GatefoldTourDelay 12 -GatefoldTourRest 3 \
    -GatefoldOpenTour "$tour" > /dev/null 2>&1 \
    || note "$i: launch failed"
  # Up to 12 s before the first tap, then three opens of at most 6 s each (the tour's own cap), 2 s open, 3 s rest.
  sleep 60
  xcrun simctl terminate "$udid" "$id" > /dev/null 2>&1
  sleep 2
  xcrun simctl spawn "$udid" log show --start "$since" --style compact --predicate "$predicate" 2>/dev/null \
    | grep -v "text:" > "$dir/reader.log"
  note "$i: $(wc -l < "$dir/reader.log") lines; tour lines $(grep -c 'tour: ' "$dir/reader.log")"
done
done
note "done"
exit 0
