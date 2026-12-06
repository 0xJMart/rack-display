#!/bin/sh
# Runs inside cage as the kiosk user: rotate the output if asked, then start Chromium.
# Rotating in the compositor (not CSS) keeps touch input and swipes lined up with the picture.
set -u

# The screen may have no power when cage starts, or be replugged later, so keep checking and
# rotate any output whose transform isn't the one asked for.
loops=
if [ -n "${KIOSK_ROTATE:-}" ] && [ "$KIOSK_ROTATE" != "0" ]; then
  (
    while :; do
      wlr-randr 2>/dev/null | awk '/^[^ ]/ {out=$1} /^  Transform:/ {print out, $2}' |
        while read -r out cur; do
          [ "$cur" = "$KIOSK_ROTATE" ] && continue
          wlr-randr --output "$out" --transform "$KIOSK_ROTATE" && echo "rotated $out to $KIOSK_ROTATE" >&2
        done
      sleep 5
    done
  ) &
  loops="$loops $!"
fi

# Chromium sometimes loses its GPU context after a week or so up: every frame then logs
# "TransferBuffer::Initialize() failed" and the page paints white (2026-11-27, 2026-12-06).
# Watch its stderr for that and stop Chromium; cage exits with it and the pod restarts both.
log=$XDG_RUNTIME_DIR/chromium.log
rm -f "$log" && mkfifo "$log"

chromium \
    --kiosk --ozone-platform=wayland --touch-events=enabled \
    --noerrdialogs --disable-infobars --no-first-run --disable-translate \
    --disable-features=TranslateUI,MediaRouter --disable-session-crashed-bubble \
    --check-for-update-interval=31536000 --password-store=basic \
    --user-data-dir=/tmp/chromium \
    "$KIOSK_URL" 2>"$log" &
pid=$!

awk -v pid="$pid" '
  { print > "/dev/stderr"; fflush("/dev/stderr") }
  /TransferBuffer::Initialize\(\) failed|AllocateRingBuffer\(\) failed/ && ++n == 20 {
    print "watchdog: Chromium lost its GPU context, restarting" > "/dev/stderr"
    system("kill " pid)
  }' <"$log" &

# Also restart every night at 04:00 (pod TZ) while the face is asleep, so it never runs long.
(
  while sleep 60; do
    [ "$(date +%H%M)" = 0400 ] && echo "watchdog: nightly restart" >&2 && kill "$pid"
  done
) &
loops="$loops $!"

wait "$pid"
# cage only exits once every copy of its child's pipe is closed, and the loops above inherited
# one, so stop them (and their sleeps) too.
for l in $loops; do kill "$l" $(pgrep -P "$l"); done 2>/dev/null
