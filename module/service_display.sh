# Display: boot reached -> clear the curve's boot guard; re-apply the colour matrix
( i=0; while [ $i -lt 90 ] && [ "$(getprop sys.boot_completed)" != 1 ]; do sleep 2; i=$((i + 1)); done
  [ "$(getprop sys.boot_completed)" = 1 ] && sh "${0%/*}/display/displayctl.sh" boot_done
  if [ -f /data/adb/metroid-fixes/display/enabled ]; then sleep 5
    { date; sh "${0%/*}/display/displayctl.sh" boot; } > /data/local/tmp/metroid-display.log 2>&1; fi ) &
