#!/system/bin/sh
# Live engine tuning, applied at once and kept across reboots:
#   sh tune.sh                                   show current values
#   sh tune.sh gain 1.6                          effects and primitives
#   sh tune.sh eff 1.4 prim 1.8 sat 2.5
#   sh tune.sh ramp_mode rise ramp_ms 380 ramp_gain 0.75 ramp_curve 2.2
#   sh tune.sh reset
# sat: 0 = original Pixel shape, 2-3 = punchier. ramp_mode: rise|ticks|steps|orig|off.
# NOPREVIEW=1 skips the test click.
MODDIR=${0%/*}
LIVE=/vendor/dsp/lost+found/phm.conf
CONF=$MODDIR/phm.conf
get() { v=$(sed -n "s/^$1=//p" $CONF); echo "${v:-$2}"; }
E=$(get gain_eff 1.45); P=$(get gain_prim 1.6); S=$(get sat 2.2)
RM=$(get ramp_mode ticks); RT=$(get ramp_ms 490); RG=$(get ramp_gain 0.3); RC=$(get ramp_curve 1.6)
[ "$1" = "reset" ] && { E=1.45; P=1.6; S=2.2; RM=ticks; RT=490; RG=0.3; RC=1.6; shift; }
while [ $# -ge 2 ]; do
  case "$1" in
    gain) E=$2; P=$2 ;;
    eff) E=$2 ;;
    prim) P=$2 ;;
    sat) S=$2 ;;
    ramp_mode) RM=$2 ;;
    ramp_ms) RT=$2 ;;
    ramp_gain) RG=$2 ;;
    ramp_curve) RC=$2 ;;
    *) echo "unknown key $1"; exit 1 ;;
  esac
  shift 2
done
printf 'gain_eff=%s\ngain_prim=%s\nsat=%s\nramp_mode=%s\nramp_ms=%s\nramp_gain=%s\nramp_curve=%s\n' \
  "$E" "$P" "$S" "$RM" "$RT" "$RG" "$RC" > $CONF
nsenter -t 1 -m -- sh -c "cat $CONF > $LIVE" 2>/dev/null
echo "gain_eff=$E gain_prim=$P sat=$S ramp=$RM/${RT}ms/$RG/^$RC  (live: $( [ -f $LIVE ] && echo yes || echo 'no - Pixel engine not active'))"
[ "$NOPREVIEW" = 1 ] || cmd vibrator_manager synced -f -d tune prebaked 0 >/dev/null 2>&1
