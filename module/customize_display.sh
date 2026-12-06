# --- Display calibration (off by default; nothing is written to the system)
mkdir -p /data/adb/metroid-fixes/display && chmod 700 /data/adb/metroid-fixes/display
ui_print "- Display: calibration $([ -f /data/adb/metroid-fixes/display/enabled ] && echo on || echo off) (WebUI)"
