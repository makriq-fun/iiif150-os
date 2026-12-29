# Bash body included by battery-guard.nix with fixed paths and thresholds.
STATE_FILE="$RUN_ROOT/battery-guard.reason"
STATUS_FILE="$RUN_ROOT/battery-guard.status"

ADC=""
for d in "$SYS_ROOT"/bus/iio/devices/iio:device*; do
  if [ -r "$d/name" ] && grep -q "mt6360-adc" "$d/name"; then
    ADC="$d"
    break
  fi
done

CHG=""
for p in "$SYS_ROOT"/class/power_supply/mt6360-chg*; do
  if [ -d "$p" ]; then
    CHG="$p"
    break
  fi
done

if [ -z "$CHG" ]; then
  log "ERROR charger unavailable"
  echo "ts=$(date -Iseconds) error=charger-unavailable" > "$STATUS_FILE"
  exit 1
fi

# The MT6360 driver returns unsigned 16-bit samples. Never use a failed
# read as an arithmetic operand or interpret it as a valid zero.
sample() {
  local raw
  if [ -n "$ADC" ] && raw=$(cat "$ADC/$1" 2>/dev/null) &&
     [[ $raw =~ ^[0-9]{1,5}$ ]] && (( 10#$raw <= 65535 )); then
    echo "$((10#$raw * $2))"
  else
    echo unknown
  fi
}

vbat_uv=$(sample in_voltage4_raw 1250)
vsys_uv=$(sample in_voltage3_raw 1250)
vbus_uv=$(sample in_voltage1_raw 6250)
# The driver reports a different IBUS scale at input limits below 400 mA.
ibus_scale=unknown
if [ -n "$ADC" ]; then
  ibus_scale=$(cat "$ADC/in_current5_scale" 2>/dev/null || echo unknown)
fi
case "$ibus_scale" in
  1900|2500) ibus_ua=$(sample in_current5_raw "$ibus_scale") ;;
  *) ibus_ua=unknown ;;
esac
ibat_ua=$(sample in_current6_raw 2500)
temp_raw=$(sample in_temp8_raw 1)
temp_jc_c=unknown
if [[ $temp_raw != unknown && $temp_raw != 0 ]]; then
  # MT6360 TEMP_JC datasheet & begonia-linux patch 0205: T = raw * 1.05 - 80 C
  # (IIO reports scale=1050 mC and offset=-76.190476 LSB).
  temp_centi_c=$(( temp_raw * 105 - 8000 ))
  temp_jc_c=$(( temp_centi_c / 100 ))
fi

# Reading online reports VBUS presence. Writing 0/1 sets/clears FSLP.
# Only status can indicate the observed pause while VBUS is present.
vbus_present=$(cat "$CHG/online" 2>/dev/null || echo unknown)
chg_status=$(cat "$CHG/status" 2>/dev/null || echo Unknown)
reason=$(cat "$STATE_FILE" 2>/dev/null || echo unknown)
error=none

# An unreadable VBUS must never trigger shutdown. A temperature fault
# must not suppress a confirmed critical discharge.
if [[ $vbat_uv != unknown && $vbus_uv != unknown ]] &&
   (( vbat_uv > 2000000 && vbat_uv <= V_CRIT_UV && vbus_uv < 4000000 )); then
  log "CRITICAL vbat=${vbat_uv}uV vbus=${vbus_uv}uV -> poweroff"
  poweroff_critical
  exit 0
fi

cv_uv=$(cat "$CHG/constant_charge_voltage" 2>/dev/null || echo unknown)
if [ "$cv_uv" != "$V_CV_UV" ]; then
  if ! echo "$V_CV_UV" > "$CHG/constant_charge_voltage"; then
    error=cv-write
  fi
  cv_uv=$(cat "$CHG/constant_charge_voltage" 2>/dev/null || echo unknown)
  if [ "$cv_uv" != "$V_CV_UV" ]; then error=cv-unverified; fi
fi

if [[ $vbat_uv == unknown || $vbus_uv == unknown || $temp_jc_c == unknown ]] ||
   (( vbat_uv <= 2000000 )); then
  error=sensor
elif [[ $vbus_present != 0 && $vbus_present != 1 ]]; then
  error=online
fi

# Keep the overvoltage latch across transient faults and thermal pauses.
# Resuming always requires a fresh temperature at or below the restart threshold.
if [[ $vbat_uv != unknown ]] && (( vbat_uv >= V_STOP_UV )); then
  reason=overvoltage
fi

action=none
if [ "$error" != none ]; then
  action=pause
elif [ "$vbus_present" = 1 ]; then
  if (( temp_centi_c >= T_STOP_C * 100 )); then
    if [ "$reason" != overvoltage ]; then reason=thermal; fi
    action=pause
  elif [[ $reason == thermal ]] && (( temp_centi_c > T_START_C * 100 )); then
    action=pause
  elif [[ $reason == overvoltage ]] && (( vbat_uv > V_START_UV )); then
    action=pause
  elif [[ $chg_status == "Not charging" ]]; then
    if (( temp_centi_c <= T_START_C * 100 && vbus_uv >= 4000000 )); then
      action=resume
    fi
  elif [[ $chg_status == Charging || $chg_status == Full ]]; then
    reason=none
  else
    error=status
    action=pause
  fi
fi

if [[ $action == pause && $vbus_present != 0 && $chg_status != "Not charging" ]]; then
  if echo 0 > "$CHG/online"; then
    log "PAUSE requested reason=$reason error=$error temp_jc=$temp_jc_c vbat_uv=$vbat_uv"
    sleep 1
  else
    error=pause-write
  fi
elif [ "$action" = resume ]; then
  if echo 1 > "$CHG/online"; then
    log "RESUME requested from=$reason temp_jc=$temp_jc_c vbat_uv=$vbat_uv"
    reason=none
    sleep 1
  else
    error=resume-write
  fi
fi
echo "$reason" > "$STATE_FILE"

chg_status=$(cat "$CHG/status" 2>/dev/null || echo Unknown)
is_paused=0
if [[ $vbus_present == 1 && $chg_status == "Not charging" ]]; then is_paused=1; fi
# The stock curve is telemetry only. Keep charger protection independent.
ntc_status=$("$BASH" "$NTC_SCRIPT" "$SYS_ROOT") ||
  ntc_status="ntc_raw=unknown bif_raw=unknown ntc_ohm=unknown temp_ntc_c=unknown"
printf 'ts=%s vbat_uv=%s vsys_uv=%s vbus_uv=%s ibus_ua=%s ibat_ua=%s temp_jc_c=%s vbus_present=%s paused=%s reason=%s status=%s cv_uv=%s error=%s %s\n' \
  "$(date -Iseconds)" "$vbat_uv" "$vsys_uv" "$vbus_uv" "$ibus_ua" "$ibat_ua" "$temp_jc_c" \
  "$vbus_present" "$is_paused" "$reason" "$chg_status" "$cv_uv" "$error" "$ntc_status" > "$STATUS_FILE"

if [ "$error" != none ]; then
  log "ERROR $error status=$chg_status reason=$reason"
  exit 1
fi
