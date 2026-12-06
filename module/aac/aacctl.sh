#!/system/bin/sh
# AAC Patcher: raises the A2DP AAC cap 165000 -> 224000 bps (Qualcomm BT stack + offload HAL).
# The system libs are never modified: originals are copied to $STORE, patched copies are built
# from them on the phone and bind-mounted over the originals. "off" unmounts and restarts BT.
#   sh aacctl.sh on | off | status | boot
STORE=/data/adb/metroid-fixes/aac
BT_DST=/apex/com.android.bt/lib64/libbluetooth_jni.so
HAL_DST=/vendor/lib64/btaudio_offload_if.so
RATE_HEX=006b0300   # 224000 LE; MTU 663 fits ~228 kbps

# boot scripts run under busybox, whose grep has no -b: use the system toybox tools
XXD=/system/bin/xxd; GREP=/system/bin/grep
hex() { $XXD -p "$1" | tr -d '\n'; }
# byte offsets of a hex regex match (even nibble offsets only)
find_hex() { hex "$1" | $GREP -ob "$2" | while IFS=: read -r o m; do [ $((o % 2)) = 0 ] && echo $((o / 2)); done; }
put_hex() { echo -n "$3" | $XXD -r -p | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }
sum() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
zyg() { pidof zygote64; }
btpid() { pidof com.android.bluetooth; }
halpid() { pidof audiohalservice.qti; }
say() { echo "$*"; }

# caps tables {80 00 01 00, 04 VBR 00 00, bitrate, 01}: expect two (VBR on/off) at 165000
patch_bt() {
  offs=$(find_hex "$1" "8000010004[08]000008884020001000000")
  [ "$(echo "$offs" | grep -c .)" = 2 ] || { say "ERR bt: caps signature not found (unsupported build)"; return 1; }
  for o in $offs; do put_hex "$1" $((o + 8)) $RATE_HEX; done
  [ "$(find_hex "$1" "8000010004[08]00000${RATE_HEX}01000000" | grep -c .)" = 2 ]
}
# offload HAL level clamp: movz Wd,#0x8488 ... movk Wd,#2,lsl#16 (=165000) -> 320000
patch_hal() {
  n=0
  for o in $(find_hex "$1" "[01][0-9a-f]919052"); do
    [ $((o % 4)) = 0 ] || continue
    rd=$(( 0x$($XXD -p -s "$o" -l 1 "$1") ))
    k=1
    while [ $k -le 16 ]; do
      if [ "$($XXD -p -s $((o + 4 * k)) -l 4 "$1")" = "$(printf '%02x00a072' $((0x40 | rd)))" ]; then
        put_hex "$1" "$o" "$(printf '%02x409c52' "$rd")"
        put_hex "$1" $((o + 4 * k)) "$(printf '%02x00a072' $((0x80 | rd)))"
        n=$((n + 1)); break
      fi
      k=$((k + 1))
    done
  done
  [ $n = 1 ] || { say "ERR hal: clamp signature found $n times (unsupported build)"; return 1; }
}

umount_all() { # ns_pid dst
  i=0; while [ $i -lt 5 ] && nsenter -t "$1" -m -- grep -q " $2 " /proc/self/mountinfo; do
    nsenter -t "$1" -m -- umount -l "$2"; i=$((i + 1)); done
}
unmount() { umount_all "$(zyg)" "$BT_DST"; umount_all 1 "$BT_DST"; umount_all 1 "$HAL_DST"; }

# (re)builds patched copies when missing or when the stock libs changed (OTA)
prepare() {
  mkdir -p "$STORE" && chmod 700 "$STORE"
  for f in bt hal; do
    [ $f = bt ] && dst=$BT_DST || dst=$HAL_DST
    nsenter -t 1 -m -- cat "$dst" > "$STORE/cur_$f.so" || { say "ERR read $dst"; return 1; }
    if [ "$(sum "$STORE/cur_$f.so")" = "$(cat "$STORE/orig_$f.sha256" 2>/dev/null)" ] && [ -f "$STORE/$f.so" ]; then
      rm -f "$STORE/cur_$f.so"; continue
    fi
    mv "$STORE/cur_$f.so" "$STORE/orig_$f.so"
    sum "$STORE/orig_$f.so" > "$STORE/orig_$f.sha256"
    cp "$STORE/orig_$f.so" "$STORE/$f.so.tmp"
    patch_$f "$STORE/$f.so.tmp" || { rm -f "$STORE/$f.so.tmp" "$STORE/$f.so"; return 1; }
    mv "$STORE/$f.so.tmp" "$STORE/$f.so"
    say "built patched $f"
  done
  chmod 644 "$STORE/bt.so" "$STORE/hal.so"
  chcon u:object_r:system_lib_file:s0 "$STORE/bt.so"; chcon u:object_r:vendor_file:s0 "$STORE/hal.so"
}

mount_on() {
  nsenter -t 1 -m -- mount -o bind,ro "$STORE/hal.so" "$HAL_DST" &&
  nsenter -t 1 -m -- mount -o bind,ro "$STORE/bt.so" "$BT_DST" &&
  nsenter -t "$(zyg)" -m -- mount -o bind,ro "$STORE/bt.so" "$BT_DST"
}

uses() { # pid file libname -> process has our copy mapped (by inode)?
  [ -n "$1" ] || return 1
  ino=$(stat -c %i "$2" 2>/dev/null); [ -n "$ino" ] || return 1
  grep "$3" /proc/$1/maps 2>/dev/null | head -1 | awk '{print $5}' | grep -qx "$ino"
}
wait_pid() { i=0; while [ $i -lt 30 ]; do [ -n "$(pidof "$1")" ] && return 0; sleep 1; i=$((i + 1)); done; return 1; }
restart() { # on|off
  kill "$(halpid)" 2>/dev/null; sleep 2; wait_pid audiohalservice.qti
  ok() { if [ "$1" = on ]; then uses "$(btpid)" "$STORE/bt.so" libbluetooth_jni; else ! uses "$(btpid)" "$STORE/bt.so" libbluetooth_jni; fi; }
  cmd bluetooth_manager disable >/dev/null 2>&1; sleep 3
  cmd bluetooth_manager enable >/dev/null 2>&1; sleep 6; wait_pid com.android.bluetooth
  ok "$1" && return 0
  # a graceful BT restart does not always respawn the process
  kill -9 "$(btpid)" 2>/dev/null; sleep 3; wait_pid com.android.bluetooth; sleep 3
  cmd bluetooth_manager enable >/dev/null 2>&1
  ok "$1" || say "WARN bluetooth process not on the wanted lib ($1)"
}

status() {
  uses "$(btpid)" "$STORE/bt.so" libbluetooth_jni && bt=1 || bt=0
  uses "$(halpid)" "$STORE/hal.so" btaudio_offload_if && hal=1 || hal=0
  [ -f "$STORE/enabled" ] && en=1 || en=0
  rate=$(logcat -d 2>/dev/null | grep "AAC HAL: bitrate" | tail -1 | sed -n 's/.*bitrate:\([0-9]*\).*/\1/p')
  echo "bt=$bt hal=$hal en=$en rate=${rate:-0}"
}

case "$1" in
  on)
    touch "$STORE/enabled" 2>/dev/null || { mkdir -p "$STORE"; touch "$STORE/enabled"; }
    unmount
    if prepare && mount_on; then restart on; else say "ERR patch not applied, stock kept"; unmount; restart off; fi
    status ;;
  off) rm -f "$STORE/enabled"; unmount; restart off; status ;;
  boot) [ -f "$STORE/enabled" ] || exit 0; prepare && mount_on && restart on; status ;;
  status) status ;;
  *) echo "usage: $0 on|off|status" ;;
esac
