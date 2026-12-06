#!/system/bin/sh
LOG=/data/local/tmp/pixel-haptics.log
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 3; done
sleep 5
SS=$(pidof system_server)
{
  echo "=== service $(date) ==="
  echo "vib_internal=$(getprop persist.sys.vib_internal)"
  echo "mounts_system_server=$(grep -c richtapresources /proc/$SS/mountinfo)"
  echo "overlay: $(cmd overlay list android 2>/dev/null | grep pixelhaptics)"
  echo "textHandle=$(cmd overlay lookup android android:bool/config_enableHapticTextHandle 2>/dev/null)"
} >> "$LOG"
