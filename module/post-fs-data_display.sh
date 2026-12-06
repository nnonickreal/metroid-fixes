# Display: mount the shadow-curve calibration before the display HAL starts (stock if none)
sh "${0%/*}/display/displayctl.sh" curve_boot > /data/local/tmp/metroid-display-pfd.log 2>&1
