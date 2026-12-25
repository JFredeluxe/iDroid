#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Boots iOS on this arm64 Linux machine under ikernel --process-limit, as the app does in
# standard mode, and says whether it got to the Home Screen and how many processes it had at
# the most. The root is IDROID_LOCAL_DIR/root (work/local by default), as fwprep install made it.
#   scripts/test-standard-mode.sh [LIMIT [SECONDS]]     24 processes, 900 seconds
# Counted from outside, as Android does: every process that runs this ikernel, whatever the
# guest calls it (a zombie runs nothing). SpringBoard writes IconState.plist once it has reached the Home Screen.
set -u
cd "$(dirname "$0")/.."
LIMIT="${1:-24}"
SECONDS_MAX="${2:-900}"
D="${IDROID_LOCAL_DIR:-$PWD/work/local}"
IKERNEL="${IKERNEL:-$PWD/build/android/ikernel}"
FWPREP="${FWPREP:-$PWD/build/host/fwprep}"
LOG="${LOG:-$D/standard-mode.log}"
echo "policy: limit $LIMIT, IDROID_BUDGET=${IDROID_BUDGET:-(the defaults)}"
ICONS="$D/root/private/var/mobile/Library/SpringBoard/IconState.plist"
[ -x "$D/root/sbin/launchd" ] || [ -f "$D/root/sbin/launchd" ] || { echo "no firmware in $D/root" >&2; exit 2; }
MODE=standard
[ "$LIMIT" -gt 0 ] || MODE=full
PORT="${IDROID_PANEL_PORT:-27042}"
export IDROID_PANEL_PORT="$PORT"
echo "jobs: ${IDROID_STANDARD_JOBS:-(all)}"
"$FWPREP" job -root "$D/root" -processes "$MODE" || { echo "fwprep job failed" >&2; exit 2; }
rm -f "$ICONS"
IKERNEL="$(readlink -f "$IKERNEL")"
guests() { ls -l /proc/[0-9]*/exe 2>/dev/null | grep -F -- "-> $IKERNEL" | sed -E 's|.*/proc/([0-9]+)/exe.*|\1|'; }
end_all() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    left=$(guests)
    [ -n "$left" ] || return 0
    # shellcheck disable=SC2086
    kill -KILL $left 2>/dev/null
    sleep 1
  done
}
[ -z "$(guests)" ] || { echo "an ikernel runs already" >&2; exit 2; }
# CA_DISABLE_ASYNCHRONOUS: as the app passes it where iOS is drawn on the CPU (Kernel.java).
setsid "$IKERNEL" --root "$D/root" --panel-port "$PORT" --system-env CA_DISABLE_ASYNCHRONOUS=1 \
  --process-limit "$LIMIT" /sbin/launchd > "$LOG" 2>&1 &
BOOT=$!
trap end_all EXIT INT TERM
start=$(date +%s)
peak=0
home=
looks=0
settled=0
while :; do
  now=$(($(date +%s) - start))
  kill -0 "$BOOT" 2>/dev/null || { echo "launchd ended after $now s"; break; }
  n=$(guests | wc -l)
  looks=$((looks + 1))
  [ "$n" -le "$peak" ] || peak=$n
  if [ -z "$home" ] && [ -s "$ICONS" ]; then
    home=$now
    echo "Home Screen after $home s"
  fi
  # Two minutes more: the system has to stay up, not just come up.
  if [ -n "$home" ] && [ $((now - home)) -ge 120 ]; then settled=1; break; fi
  [ "$now" -lt "$SECONDS_MAX" ] || { echo "no Home Screen within $SECONDS_MAX s"; break; }
  sleep "${IDROID_LOOK:-0.2}"
done
# IconState.plist alone is no proof: a phone showed no picture at all. Somebody has to see one.
picture=0
python3 scripts/panel-look.py && picture=1
echo "limit $LIMIT: at most $peak processes in $looks looks"
echo "ended for room: $(grep -ac 'ended for room' "$LOG"), refused: $(grep -ac 'no room for another process' "$LOG")"
echo "most often ended:"
grep -a 'ended for room' "$LOG" | sed -E 's/.*\(([^,]*), host.*/\1/' | sort | uniq -c | sort -rn | head -15
echo "who held the places, name(seconds lived/idle), the first look and the last two:"
grep -a 'ikernel: budget:' "$LOG" | sed -n '1p'
grep -a 'ikernel: budget:' "$LOG" | tail -2
echo "running at the end:"
for p in $(guests); do ps -o pid=,etimes=,time=,rss=,stat= -p "$p"; done
fail=0
[ "$settled" = 1 ] || { echo "did not settle on the Home Screen"; fail=1; }
[ "$picture" = 1 ] || { echo "no picture on the panel"; fail=1; }
# ikernel's own check of an executable is a helper process for a moment, outside its count.
[ "$LIMIT" -le 0 ] || [ "$peak" -le $((LIMIT + 2)) ] || { echo "more processes than the limit and its helpers"; fail=1; }
[ "$fail" = 0 ] && echo "ok: standard mode" || { echo "FAILED: standard mode"; tail -60 "$LOG"; }
exit $fail
