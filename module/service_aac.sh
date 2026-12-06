i=0; while [ $i -lt 60 ] && { [ -z "$(pidof com.android.bluetooth)" ] || [ -z "$(pidof audiohalservice.qti)" ]; }; do sleep 2; i=$((i + 1)); done
sleep 10
{ date; sh "${0%/*}/aac/aacctl.sh" boot; } > /data/local/tmp/metroid-aac.log 2>&1
