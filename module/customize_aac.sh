# --- AAC Patcher (on by default; the patch is built on the phone at boot)
for old in pixel-haptics-metroid aac224; do
  [ -d "/data/adb/modules/$old" ] && touch "/data/adb/modules/$old/remove" && ui_print "- Old module $old will be removed on reboot"
done
if [ ! -d /data/adb/metroid-fixes/aac ]; then
  mkdir -p /data/adb/metroid-fixes/aac && chmod 700 /data/adb/metroid-fixes/aac && touch /data/adb/metroid-fixes/aac/enabled
fi
ui_print "- AAC Patcher: $([ -f /data/adb/metroid-fixes/aac/enabled ] && echo "224 kbps on" || echo off) (toggle in the WebUI)"
