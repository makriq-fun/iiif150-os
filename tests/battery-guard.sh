#!/usr/bin/env bash
set -euo pipefail
export SYS_ROOT="$PWD/sys" RUN_ROOT="$PWD/run"
export V_CV_UV=3900000 V_STOP_UV=3980000 V_START_UV=3880000 V_CRIT_UV=3350000
export T_STOP_C=45 T_START_C=40
log() { echo "$*"; }
poweroff_critical() { touch "$RUN_ROOT/poweroff"; }
sleep() { :; }
export -f log poweroff_critical sleep
adc="$SYS_ROOT/bus/iio/devices/iio:device0"
chg="$SYS_ROOT/class/power_supply/mt6360-chg"
mkdir -p "$adc" "$chg" "$RUN_ROOT"
echo mt6360-adc > "$adc/name"
echo 3080 > "$adc/in_voltage4_raw"
echo 800 > "$adc/in_voltage1_raw"
echo 1 > "$chg/online"
echo 4200000 > "$chg/constant_charge_voltage"
echo Charging > "$chg/status"
state="$RUN_ROOT/battery-guard.reason"
status="$RUN_ROOT/battery-guard.status"
guard=$1
export NTC_SCRIPT=$2

# Pause at 45 C (raw=120 -> 46.00 C; raw=119 -> 44.95 C), then lose the temperature sensor during the pause.
echo 120 > "$adc/in_temp8_raw"
bash -eu "$guard"
test "$(cat "$chg/constant_charge_voltage")" = 3900000
test "$(cat "$chg/online")" = 0
test "$(cat "$state")" = thermal
grep -q 'temp_ntc_c=unknown' "$status"
echo "Not charging" > "$chg/status"
rm "$adc/in_temp8_raw"
for sample in missing "" malformed 0 65536; do
  if [ "$sample" != missing ]; then echo "$sample" > "$adc/in_temp8_raw"; fi
  # The real driver's online reads always return 1 while connected. The
  # second line is a sentinel to detect even a redundant write of 1.
  printf '1\n\n' > "$chg/online"
  if bash -eu "$guard"; then exit 1; fi
  test "$(wc -l < "$chg/online")" = 2
  grep -q 'temp_jc_c=unknown .*error=sensor' "$status"
  test "$(cat "$state")" = thermal
done
# 40.75 C (raw=115) rounds down to 40 for display, but is still above the 40.00 C resume threshold.
echo 115 > "$adc/in_temp8_raw"
bash -eu "$guard"
test "$(wc -l < "$chg/online")" = 2
# 39.70 C (raw=114) is below the 40.00 C resume threshold.
echo 114 > "$adc/in_temp8_raw"
bash -eu "$guard"
test "$(wc -l < "$chg/online")" = 1
test "$(cat "$state")" = none

# A critical read failure must also stop active charging. Keep the
# overvoltage latch until voltage drops below the resume threshold.
echo Charging > "$chg/status"
echo 3200 > "$adc/in_voltage4_raw"
rm "$adc/in_temp8_raw"
if bash -eu "$guard"; then exit 1; fi
test "$(cat "$chg/online")" = 0
echo 108 > "$adc/in_temp8_raw"
echo "Not charging" > "$chg/status"
printf '1\n\n' > "$chg/online"
echo 3120 > "$adc/in_voltage4_raw"
bash -eu "$guard"
test "$(cat "$state")" = overvoltage
test "$(wc -l < "$chg/online")" = 2
echo 3080 > "$adc/in_voltage4_raw"
bash -eu "$guard"
test "$(cat "$state")" = none
test "$(wc -l < "$chg/online")" = 1

# Missing VBUS is different from a valid 0 V sample.
echo 2600 > "$adc/in_voltage4_raw"
rm "$adc/in_voltage1_raw"
if bash -eu "$guard"; then exit 1; fi
test ! -e "$RUN_ROOT/poweroff"
echo 0 > "$adc/in_voltage1_raw"
bash -eu "$guard"
test -e "$RUN_ROOT/poweroff"

# Standalone estimation and guard integration, with reversed IIO enumeration.
pmic="$SYS_ROOT/bus/iio/devices/iio:device7"
mkdir "$pmic"
echo MT6359 > "$pmic/name"
echo batt_temp > "$pmic/in_temp1_label"
echo bif_v > "$pmic/in_voltage8_label"
echo 2550 > "$pmic/in_voltage8_raw"
echo 750 > "$pmic/in_temp1_raw"
bash "$NTC_SCRIPT" "$SYS_ROOT" | grep -q 'ntc_ohm=10000 temp_ntc_c=25.0'
echo 2547 > "$pmic/in_voltage8_raw"
echo 630 > "$pmic/in_temp1_raw"
echo 3080 > "$adc/in_voltage4_raw"
echo 800 > "$adc/in_voltage1_raw"
echo 70 > "$adc/in_current5_raw"
echo 1900 > "$adc/in_current5_scale"
bash -eu "$guard"
grep -q 'ibus_ua=133000 .*ntc_ohm=7887 temp_ntc_c=31.6' "$status"
for invalid in 0 1 2547 4095 bad; do
  echo "$invalid" > "$pmic/in_temp1_raw"
  if bash "$NTC_SCRIPT" "$SYS_ROOT"; then exit 1; fi
done
echo 630 > "$pmic/in_temp1_raw"
echo 1400 > "$pmic/in_voltage8_raw"
if bash "$NTC_SCRIPT" "$SYS_ROOT"; then exit 1; fi
