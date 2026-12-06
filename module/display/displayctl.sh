#!/system/bin/sh
# Display calibration: per-channel gain (white balance) and black-level offset, plus an extra
# correction that fades in below a backlight level (the panel turns green when dim).
# Applied as the SurfaceFlinger color matrix (code 1015 -> HWC -> DSPP PCC, in linear light),
# so nothing on disk is changed. Adaptive white balance writes the same matrix, so it is
# switched off while this is on and restored on "off".
# The matrix is linear, so it cannot bend the shadows. For that, "curve" rebuilds the panel's QDCM
# calibration with a per-channel shadow curve on its gamma (GC) LUT and bind-mounts it over the
# vendor file. The display HAL reads it only at start, so applying restarts the UI (~20 s).
#   sh displayctl.sh on | off | status | reset | set K=V... | curve | curve_off
STORE=/data/adb/metroid-fixes/display
CONF=$STORE/conf
BL=/sys/class/backlight/panel0-backlight/brightness
DWB=display_white_balance_enabled

defaults() {
  RG=1; GG=1; BG=1; RO=0; GO=0; BO=0          # everywhere: gain, black offset (8-bit codes)
  LRG=1; LGG=1; LBG=1; LRO=0; LGO=0; LBO=0    # extra at minimum brightness
  LOW_BL=1200; MIN_BL=25                      # extra fades in from LOW_BL down to MIN_BL
  CR=1; CG=1; CB=1; CW=0.4                    # shadow curve: channel multiplier at black, fades out by signal CW
}
load() { defaults; [ -f "$CONF" ] && . "$CONF"; }
# settings get, retried: the first binder call of a fresh su shell sometimes fails ("Failed transaction")
sget() { for _ in 1 2 3; do v=$(settings get secure "$1" 2>/dev/null); echo "$v" | grep -qxE -- '-?[0-9]+|null' && { echo "$v"; return 0; }; sleep 1; done; return 1; }
pid() { cat "$STORE/pid" 2>/dev/null; }
running() { p=$(pid); [ -n "$p" ] && [ -d "/proc/$p" ] && grep -q displayctl "/proc/$p/cmdline" 2>/dev/null; }

# system features that own the matrix while active (night light, inversion, colour correction, extra dim)
system_busy() {
  settings list secure 2>/dev/null | grep -qE "^(night_display_activated|accessibility_display_inversion_enabled|accessibility_display_daltonizer_enabled|reduce_bright_colors_activated)=1$"
}

# prints the 16 matrix floats for backlight $1 (column-major, offsets in linear light)
matrix() {
  awk -v bl="$1" -v lo="$LOW_BL" -v mn="$MIN_BL" \
      -v g="$RG $GG $BG" -v o="$RO $GO $BO" -v lg="$LRG $LGG $LBG" -v loff="$LRO $LGO $LBO" 'BEGIN {
    f = (lo > mn) ? (lo - bl) / (lo - mn) : 0; if (f < 0) f = 0; if (f > 1) f = 1
    split(g, G); split(o, O); split(lg, LG); split(loff, LO)
    for (c = 1; c <= 3; c++) {
      gain[c] = G[c] * (1 + f * (LG[c] - 1))
      code = O[c] + f * LO[c]                  # signed 8-bit code lift at black
      v = code / 255; off[c] = (v < 0 ? -1 : 1) * (v < 0 ? -v : v) ^ 2.2
    }
    printf "f %.5f f 0 f 0 f 0 f 0 f %.5f f 0 f 0 f 0 f 0 f %.5f f 0 f %.6f f %.6f f %.6f f 1\n", gain[1], gain[2], gain[3], off[1], off[2], off[3]
    printf "%.3f\n", f > "/dev/stderr" }' 2>"$STORE/fade"
}
send() { service call SurfaceFlinger 1015 i32 1 $1 >/dev/null 2>&1; }
apply() { # [force]
  b=$(cat "$BL" 2>/dev/null); [ "${b:-0}" -gt 0 ] || return 0
  m=$(matrix "$b")
  [ "$1" = force ] || [ "$m" != "$(cat "$STORE/applied" 2>/dev/null)" ] || return 0
  send "$m" && echo "$m" > "$STORE/applied"
}

daemon() {
  echo $$ > "$STORE/pid"
  n=0; busy=0
  while [ -f "$STORE/enabled" ]; do
    load # the WebUI rewrites it at any time
    if [ $((n % 10)) = 0 ]; then # every ~10 s: respect system features, re-assert our matrix
      if system_busy; then busy=1; rm -f "$STORE/applied"
      else [ $busy = 1 ] && busy=0; apply force; fi
    elif [ $busy = 0 ]; then apply; fi
    n=$((n + 1)); sleep 1
  done
  rm -f "$STORE/pid"
}

start() {
  running && return 0
  setsid sh "$0" daemon </dev/null >/dev/null 2>&1 &
  sleep 1
}

on() {
  mkdir -p "$STORE" && chmod 700 "$STORE"
  # verify before changing anything: SurfaceFlinger takes a matrix, backlight is readable
  [ -r "$BL" ] || { echo "ERR backlight node not found"; return 1; }
  service check SurfaceFlinger 2>&1 | grep -q found || { echo "ERR SurfaceFlinger not found"; return 1; }
  if [ ! -f "$STORE/orig_dwb" ]; then o=$(sget $DWB) || { echo "ERR cannot read $DWB"; return 1; }; echo "$o" > "$STORE/orig_dwb"; fi
  touch "$STORE/enabled"
  settings put secure $DWB 0
  sleep 1 # let the adaptive white balance drop its matrix first
  load; rm -f "$STORE/applied"; apply force
  start
}

off() {
  rm -f "$STORE/enabled"
  p=$(pid); [ -n "$p" ] && kill "$p" 2>/dev/null; rm -f "$STORE/pid" "$STORE/applied"
  send "f 1 f 0 f 0 f 0 f 0 f 1 f 0 f 0 f 0 f 0 f 1 f 0 f 0 f 0 f 0 f 1"
  if [ -f "$STORE/orig_dwb" ]; then # restoring the setting makes the system re-send its own matrix
    o=$(cat "$STORE/orig_dwb")
    if [ "$o" = null ] || ! echo "$o" | grep -qxE -- '-?[0-9]+'; then settings delete secure $DWB >/dev/null; else settings put secure $DWB "$o"; fi
    rm -f "$STORE/orig_dwb"; sleep 1
  fi
}

set_kv() { # K=V ... ; only known keys with numeric values
  mkdir -p "$STORE"; load
  for kv in "$@"; do
    k=${kv%%=*}; v=${kv#*=}
    case "$k" in RG|GG|BG|RO|GO|BO|LRG|LGG|LBG|LRO|LGO|LBO|LOW_BL|MIN_BL|CR|CG|CB|CW) ;; *) echo "ERR key $k"; continue ;; esac
    echo "$v" | grep -qE '^-?[0-9]+(\.[0-9]+)?$' || { echo "ERR value $kv"; continue; }
    eval "$k=$v"
  done
  for k in RG GG BG RO GO BO LRG LGG LBG LRO LGO LBO LOW_BL MIN_BL CR CG CB CW; do eval "echo $k=\$$k"; done > "$CONF.tmp" && mv "$CONF.tmp" "$CONF"
  [ -f "$STORE/enabled" ] && apply force
}

status() {
  load
  [ -f "$STORE/enabled" ] && en=1 || en=0
  running && run=1 || run=0
  system_busy && busy=1 || busy=0
  b=$(cat "$BL" 2>/dev/null)
  mkdir -p "$STORE"; [ $en = 1 ] || matrix "${b:-0}" >/dev/null
  echo "en=$en run=$run busy=$busy bl=${b:-0} fade=$(cat "$STORE/fade" 2>/dev/null || echo 0) dwb=$(sget $DWB)"
  echo "conf RG=$RG GG=$GG BG=$BG RO=$RO GO=$GO BO=$BO LRG=$LRG LGG=$LGG LBG=$LBG LRO=$LRO LGO=$LGO LBO=$LBO LOW_BL=$LOW_BL MIN_BL=$MIN_BL CR=$CR CG=$CG CB=$CB CW=$CW"
  mounted && cm=1 || cm=0
  echo "curve=$cm $(sed 's/C\([RGBW]\)=/aC\1=/g' "$STORE/curve.applied" 2>/dev/null)"
}

QDCM="/vendor/etc/display/qdcm_calib_data_rm692j0_amoled_fhd+_120hz_cmd_mode_dsi_boe_panel_with_DSC.json"
QDCM_SHA=9280e8ff70d70dbc43067204a14c6cc37c063c677a1e03f1636eba7d5c291906
BB=/data/adb/ksu/bin/busybox; [ -x $BB ] || BB=   # busybox awk is ~12x faster than the system one
HWC=vendor.qti.hardware.display.composer-service
mounted() { grep -qF "$QDCM" /proc/1/mountinfo 2>/dev/null; }
umount_qdcm() { i=0; while [ $i -lt 5 ] && mounted; do nsenter -t 1 -m -- umount -l "$QDCM"; i=$((i + 1)); done; }
mount_qdcm() {
  chcon u:object_r:vendor_configs_file:s0 "$STORE/curve.json" && chmod 644 "$STORE/curve.json" &&
  nsenter -t 1 -m -- mount -o bind,ro "$STORE/curve.json" "$QDCM"
}
restart_hwc() { # SurfaceFlinger and the UI restart with it
  sync; kill "$(pidof $HWC)" 2>/dev/null
}
# if the display HAL keeps dying with our file mounted, drop the curve so it comes back on stock
guard_hwc() {
  last=""; n=0; i=0
  while [ $i -lt 90 ] && mounted; do
    p=$(pidof $HWC)
    if [ -n "$p" ] && [ "$p" != "$last" ]; then [ -n "$last" ] && n=$((n + 1)); last=$p; fi
    if [ $n -ge 2 ]; then
      umount_qdcm; mv "$STORE/curve.json" "$STORE/curve.failed"; rm -f "$STORE/curve.applied"
      echo "curve dropped: display HAL crashed with it"; return 1
    fi
    sleep 1; i=$((i + 1))
  done
}
spawn_guard() { setsid sh "$0" guard </dev/null >>/data/local/tmp/metroid-display-guard.log 2>&1 & }
curve() {
  load; mkdir -p "$STORE"
  umount_qdcm
  if [ "$CR" = 1 ] && [ "$CG" = 1 ] && [ "$CB" = 1 ]; then
    rm -f "$STORE/curve.json" "$STORE/curve.applied"; echo "curve: stock"; return 0
  fi
  # verify before changing anything: the stock file is the one this was written for
  nsenter -t 1 -m -- cat "$QDCM" > "$STORE/qdcm_orig.json" || { echo "ERR read $QDCM"; return 1; }
  [ "$(sha256sum "$STORE/qdcm_orig.json" | cut -d' ' -f1)" = "$QDCM_SHA" ] || { echo "ERR unknown calibration file (other build), nothing changed"; return 1; }
  $BB awk -v s="$CR $CG $CB" -v b="$CW" -f "${0%/*}/qdcm.awk" "$STORE/qdcm_orig.json" > "$STORE/curve.tmp" || { rm -f "$STORE/curve.tmp"; echo "ERR curve build failed"; return 1; }
  o=$(stat -c %s "$STORE/qdcm_orig.json"); n=$(stat -c %s "$STORE/curve.tmp")
  [ "$n" -gt "$o" ] && [ "$n" -lt $((o + o / 4)) ] || { rm -f "$STORE/curve.tmp"; echo "ERR curve size $n vs $o"; return 1; }
  mv "$STORE/curve.tmp" "$STORE/curve.json"; rm -f "$STORE/qdcm_orig.json"
  mount_qdcm || { umount_qdcm; echo "ERR mount failed"; return 1; }
  echo "CR=$CR CG=$CG CB=$CB CW=$CW" > "$STORE/curve.applied"
  echo "curve: applied"
}
# post-fs-data: mount before the display HAL starts. Two boots without reaching boot_completed -> drop it.
curve_boot() {
  [ -f "$STORE/curve.json" ] || return 0
  n=$(cat "$STORE/boot_try" 2>/dev/null || echo 0)
  if [ "$n" -ge 2 ]; then mv "$STORE/curve.json" "$STORE/curve.failed"; rm -f "$STORE/boot_try" "$STORE/curve.applied"; return 0; fi
  echo $((n + 1)) > "$STORE/boot_try"
  [ "$(sha256sum "$QDCM" | cut -d' ' -f1)" = "$QDCM_SHA" ] || return 0 # OTA changed it: stay stock
  mount_qdcm && spawn_guard
}

case "$1" in
  on) on && status ;;
  off) off; status ;;
  boot) [ -f "$STORE/enabled" ] || exit 0; on && status ;;
  set) shift; set_kv "$@" ;;  # no status: called on every slider move
  reset) rm -f "$CONF"; [ -f "$STORE/enabled" ] && { load; apply force; }; status ;;
  daemon) load; daemon ;;
  status) status ;;
  curve) curve && { [ "$2" = norestart ] || { restart_hwc; mounted && guard_hwc; }; } ;;
  guard) guard_hwc ;;
  curve_off) set_kv CR=1 CG=1 CB=1; curve && { [ "$2" = norestart ] || restart_hwc; } ;;
  curve_boot) curve_boot ;;
  boot_done) rm -f "$STORE/boot_try" ;;
  *) echo "usage: $0 on|off|status|reset|set K=V...|curve|curve_off" ;;
esac
