#!/usr/bin/env bash
# Read-only R2022 estimate. See docs/BATTERY.md for the calibration source.
set -eu
sys=${1:-/sys}
export LC_ALL=C

# Both 12-bit channels have the same 4500 mV full scale. Use the actual
# reference sample so the conversion is independent of its nominal value.
for dev in "$sys"/bus/iio/devices/iio:device*; do
  [[ -r $dev/name && $(<"$dev/name") == MT6359 ]] || continue
  [[ $(<"$dev/in_temp1_label") == batt_temp && $(<"$dev/in_voltage8_label") == bif_v ]] || continue
  ntc=$(<"$dev/in_temp1_raw")
  bif=$(<"$dev/in_voltage8_raw")
  [[ $ntc =~ ^[1-9][0-9]{0,3}$ && $bif =~ ^[1-9][0-9]{0,3}$ ]] || exit 1
  # Reject open/short circuits and VBIF outside 2.5–3.0 V.
  (( ntc < bif && bif * 4500 >= 2500 * 4096 && bif * 4500 <= 3000 * 4096 )) || exit 1
  delta=$((bif - ntc))
  ohms=$(( (24000 * ntc + delta / 2) / delta ))

  # Resistance (ohms), -40 to +60 C in 5 C steps. Never clamp a bad sample.
  curve=(195652 148171 113347 87559 68237 53650 42506 33892 27219 22021
         17926 14674 12081 10000 8315 6948 5834 4917 4161 3535 3014)
  for ((i=1; i<${#curve[@]}; i++)); do
    cold=${curve[i-1]}
    hot=${curve[i]}
    if (( ohms <= cold && ohms >= hot )); then
      span=$((cold - hot))
      tenths=$(( -400 + (i-1)*50 + ((cold-ohms)*50 + span/2)/span ))
      sign=""
      if (( tenths < 0 )); then sign="-"; tenths=$((-tenths)); fi
      printf 'ntc_raw=%d bif_raw=%d ntc_ohm=%d temp_ntc_c=%s%d.%d\n' \
        "$ntc" "$bif" "$ohms" "$sign" "$((tenths/10))" "$((tenths%10))"
      exit 0
    fi
  done
  exit 1
done
exit 1
