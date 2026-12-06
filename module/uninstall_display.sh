# Display: give adaptive white balance back once the system is up (settings needs system_server)
if [ -f /data/adb/metroid-fixes/display/orig_dwb ]; then
  o=$(cat /data/adb/metroid-fixes/display/orig_dwb)
  case "$o" in ''|*[!0-9-]*) cmd="settings delete secure display_white_balance_enabled" ;;
                *) cmd="settings put secure display_white_balance_enabled $o" ;; esac
  setsid sh -c "while [ \"\$(getprop sys.boot_completed)\" != 1 ]; do sleep 2; done; sleep 5; $cmd" </dev/null >/dev/null 2>&1 &
fi
