#!/system/bin/sh
# su -c "sh /data/adb/modules/pixel-haptics-metroid/verify.sh"
MODDIR=${0%/*}
TARGET=/vendor/etc/richtapresources
SS=$(pidof system_server)
HP=$(pidof vendor.qti.hardware.vibrator.service)
if [ -n "$HP" ] && grep -q libphmvib /proc/$HP/maps; then SHIM=1; SRC=richtapmarkers; else SHIM=0; SRC=richtapresources; fi
echo "HAL shim: $([ $SHIM = 1 ] && echo "LOADED (pid $HP)" || echo "not loaded")"
PASS=0; FAIL=0
while read -r sum rel; do
  [ -z "$rel" ] && continue
  want=$(sha256sum "$MODDIR/$SRC/$rel" 2>/dev/null | cut -d' ' -f1)
  have=$(nsenter -t "$SS" -m -- sha256sum "$TARGET/$rel" 2>/dev/null | cut -d' ' -f1)
  if [ -n "$want" ] && [ "$want" = "$have" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "NOT ACTIVE: $rel"; fi
done < "$MODDIR/stock.sha256"
echo "prebaked HE ($SRC) served to system_server: $PASS / 21"
dumpsys vibrator_manager 2>/dev/null | grep -m2 -E "capabilities =|supportedPrimitives" | sed 's/^ */  /'
echo "vib_internal=$(getprop persist.sys.vib_internal) (expected 0)"
echo "overlay: $(cmd overlay list android | grep pixelhaptics)"
echo "config_enableHapticTextHandle=$(cmd overlay lookup android android:bool/config_enableHapticTextHandle)"
echo "--- boot log ---"; tail -8 /data/local/tmp/pixel-haptics.log
[ "$FAIL" -eq 0 ] && echo "RESULT: OK" || { echo "RESULT: NOT ACTIVE (see log)"; exit 1; }
