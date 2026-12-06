#!/system/bin/sh
# Undoes the mounts right away; stock is fully back after the next reboot.
# User presets in /data/adb/pixel-haptics stay (exports in Download are untouched as well).
MODDIR=${0%/*}
TARGET=/vendor/etc/richtapresources
while read -r sum rel; do
  [ -n "$rel" ] && umount "$TARGET/$rel" 2>/dev/null
done < "$MODDIR/stock.sha256"
if grep -q "^phm_ovl /product/overlay" /proc/mounts; then
  umount -l /product/overlay 2>/dev/null; umount -l /mnt/phm_ovl 2>/dev/null
fi
umount /vendor/bin/hw/vendor.qti.hardware.vibrator.service 2>/dev/null
umount -l /vendor/dsp/lost+found 2>/dev/null
setprop ctl.restart vendor.qti.vibrator
rm -rf /data/nativetest64/vendor/phm
resetprop -p --delete persist.sys.vib_internal 2>/dev/null
