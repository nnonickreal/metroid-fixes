#!/system/bin/sh
# pixel-haptics-metroid @VERSION@
#  1. framework RRO overlay
#  2. phmvib HAL shim, only if the build and the stock HAL hash match; rolled back unless it is
#     confirmed loaded in the HAL process
#  3. prebaked HE files: markers for the shim, or RichTap fallback patterns without it; only if
#     every stock HE file still matches its hash
MODDIR=${0%/*}
TARGET=/vendor/etc/richtapresources
LOG=/data/local/tmp/pixel-haptics.log
BUILD=@BUILD_INCREMENTAL@
SVC=/vendor/bin/hw/vendor.qti.hardware.vibrator.service
NT=/data/nativetest64/vendor/phm
LIBDIR=/vendor/dsp/lost+found
[ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 65536 ] && : > "$LOG"
echo "=== post-fs-data @VERSION@ $(date) build=$(getprop ro.build.version.incremental) ===" >> "$LOG"
ON_BUILD=0; [ "$(getprop ro.build.version.incremental)" = "$BUILD" ] && ON_BUILD=1

# 1. overlay: tmpfs copy of /product/overlay plus our APK
if [ $ON_BUILD = 1 ] && [ -f "$MODDIR/overlay/PixelHapticsMetroid.apk" ]; then
  D=/mnt/phm_ovl
  if ! grep -q "^phm_ovl " /proc/mounts; then
    mkdir -p $D
    if mount -t tmpfs -o mode=0755,context=u:object_r:system_file:s0 phm_ovl $D 2>>"$LOG" &&
       cp -a /product/overlay/. $D/ 2>>"$LOG" &&
       cp "$MODDIR/overlay/PixelHapticsMetroid.apk" $D/ && chmod 0644 $D/PixelHapticsMetroid.apk &&
       mount --bind $D /product/overlay 2>>"$LOG"; then
      echo "overlay dir mounted ($(ls /product/overlay | wc -l) entries)" >> "$LOG"
    else
      echo "overlay dir mount FAILED - text-handle overlay inactive" >> "$LOG"; umount $D 2>/dev/null
    fi
  fi
fi

# 2. HAL shim
shim_down() {
  umount $SVC 2>/dev/null; umount $LIBDIR 2>/dev/null
  setprop ctl.restart vendor.qti.vibrator
}
SHIM=0
if [ -f "$MODDIR/disable_shim" ]; then
  echo "shim disabled by $MODDIR/disable_shim" >> "$LOG"
elif [ $ON_BUILD = 1 ] && [ "$(sha256sum $SVC | cut -d' ' -f1)" = "$(cat $MODDIR/hal/stock_svc.sha256)" ]; then
  mkdir -p $NT && chmod 0755 /data/nativetest64 /data/nativetest64/vendor $NT
  restorecon -R /data/nativetest64
  rm -f $NT/disable
  cp $SVC $NT/vendor.qti.hardware.vibrator.service && chmod 0755 $NT/vendor.qti.hardware.vibrator.service
  chcon u:object_r:hal_vibrator_default_exec:s0 $NT/vendor.qti.hardware.vibrator.service
  # tmpfs over an empty /vendor dir: the vendor linker namespace allows it, and it is not nosuid
  # (init has to transition into the HAL domain from the wrapper)
  if mount -t tmpfs -o mode=0755,rootcontext=u:object_r:vendor_file:s0 phmlib $LIBDIR 2>>"$LOG" &&
     cp "$MODDIR/hal/libphmvib.so" $LIBDIR/ && chmod 0644 $LIBDIR/libphmvib.so &&
     chcon u:object_r:vendor_file:s0 $LIBDIR/libphmvib.so &&
     cp "$MODDIR/phm.conf" $LIBDIR/phm.conf && chmod 0644 $LIBDIR/phm.conf &&
     chcon u:object_r:vendor_file:s0 $LIBDIR/phm.conf &&
     cp "$MODDIR/hal/vibwrap" $LIBDIR/ && chmod 0755 $LIBDIR/vibwrap &&
     chcon u:object_r:hal_vibrator_default_exec:s0 $LIBDIR/vibwrap &&
     mount --bind $LIBDIR/vibwrap $SVC 2>>"$LOG"; then
    setprop ctl.restart vendor.qti.vibrator
    i=0
    while [ $i -lt 20 ]; do
      sleep 0.25; i=$((i + 1))
      P=$(pidof vendor.qti.hardware.vibrator.service)
      [ -n "$P" ] && grep -q libphmvib /proc/$P/maps 2>/dev/null && { SHIM=1; break; }
    done
  fi
  if [ $SHIM = 1 ]; then
    echo "shim LOADED in HAL pid $P" >> "$LOG"
  else
    echo "shim NOT loaded - rolled back to stock HAL" >> "$LOG"; shim_down
  fi
else
  echo "shim skipped (build or HAL binary hash mismatch)" >> "$LOG"
fi

# 3. prebaked HE files
BAD=0
while read -r sum rel; do
  [ -z "$rel" ] && continue
  cur=$(sha256sum "$TARGET/$rel" 2>/dev/null | cut -d' ' -f1)
  [ "$cur" != "$sum" ] && { BAD=$((BAD + 1)); echo "HASH MISMATCH $rel" >> "$LOG"; }
done < "$MODDIR/stock.sha256"
if [ "$BAD" -ne 0 ]; then
  echo "HE GUARD FAILED ($BAD) - stock HE files stay" >> "$LOG"
  exit 0
fi
if [ $SHIM = 1 ]; then SRC="$MODDIR/richtapmarkers"; else SRC="$MODDIR/richtapresources"; fi
chcon -R u:object_r:vendor_configs_file:s0 "$SRC" 2>>"$LOG"
resetprop persist.sys.vib_internal 0 2>>"$LOG"   # drops Nothing's 50 ms gap between effects
OK=0; FAIL=0
while read -r sum rel; do
  [ -z "$rel" ] && continue
  if mount --bind "$SRC/$rel" "$TARGET/$rel" 2>>"$LOG"; then OK=$((OK + 1)); else FAIL=$((FAIL + 1)); fi
done < "$MODDIR/stock.sha256"
echo "HE source=$(basename $SRC) mounted=$OK failed=$FAIL (expected 21/0)" >> "$LOG"
