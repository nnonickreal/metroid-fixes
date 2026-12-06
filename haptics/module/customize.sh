# KernelSU / Magisk install-time checks for pixel-haptics-metroid @VERSION@
DEV=$(getprop ro.product.vendor.device)
INC=$(getprop ro.build.version.incremental)
ui_print "- Hello! Making phones even better..."
ui_print "- Pixel Haptics for Nothing Phone (3) @VERSION@"
if [ "$DEV" != "Metroid" ]; then
  abort "! This module is only for Nothing Phone (3) (Metroid). Found: $DEV"
fi
if [ "$INC" != "@BUILD_INCREMENTAL@" ]; then
  ui_print "! Nothing OS build $INC differs from the tested @BUILD_INCREMENTAL@."
  ui_print "! Patterns are mounted only if the stock files still match their hashes;"
  ui_print "! the text-handle overlay stays inactive on other builds."
fi
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm_recursive "$MODPATH/overlay" 0 0 0755 0644 u:object_r:system_file:s0
chcon -R u:object_r:vendor_configs_file:s0 "$MODPATH/richtapresources"
ui_print "- Reboot to activate! (and have a great day 👀)"
ui_print "- Check with: su -c sh /data/adb/modules/pixel-haptics-metroid/verify.sh"