{ config, lib, pkgs, ... }:

let
  cfg = config.services.iiif150.batteryGuard;

  batteryGuard = pkgs.writeShellScript "iiif150-battery-guard" ''
    set -eu

    V_CV_UV=${toString cfg.chargeVoltageUv}
    V_STOP_UV=${toString cfg.stopVoltageUv}
    V_START_UV=${toString cfg.startVoltageUv}
    T_STOP_C=${toString cfg.stopTempC}
    T_START_C=${toString cfg.startTempC}
    V_CRIT_UV=${toString cfg.criticalVoltageUv}

    STATE_FILE="/run/battery-guard.reason"
    STATUS_FILE="/run/battery-guard.status"

    # Locate mt6360-adc IIO device and mt6360-chg power_supply dynamically
    ADC=""
    for d in /sys/bus/iio/devices/iio:device*; do
      if [ -r "$d/name" ] && grep -q "mt6360-adc" "$d/name" 2>/dev/null; then
        ADC="$d"
        break
      fi
    done

    CHG=""
    for p in /sys/class/power_supply/mt6360-chg*; do
      if [ -d "$p" ]; then
        CHG="$p"
        break
      fi
    done

    [ -n "$ADC" ] && [ -n "$CHG" ] || exit 0

    # MT6360 ADC scaling (drivers/iio/adc/mt6360-adc.c):
    # - in_voltage4 (vbat):    1250 uV/LSB
    # - in_voltage3 (vsys):    1250 uV/LSB
    # - in_voltage1 (vbusdiv5): 6250 uV/LSB
    # - in_current5 (ibus):    2500 uA/LSB
    # - in_current6 (ibat):    2500 uA/LSB
    # - in_temp8    (temp_jc): (raw - 80) * 1.05 C (charger IC junction temp)
    vbat_raw=$(cat "$ADC/in_voltage4_raw" 2>/dev/null || echo 0)
    vsys_raw=$(cat "$ADC/in_voltage3_raw" 2>/dev/null || echo 0)
    vbus_raw=$(cat "$ADC/in_voltage1_raw" 2>/dev/null || echo 0)
    ibus_raw=$(cat "$ADC/in_current5_raw" 2>/dev/null || echo 0)
    ibat_raw=$(cat "$ADC/in_current6_raw" 2>/dev/null || echo 0)
    temp_raw=$(cat "$ADC/in_temp8_raw" 2>/dev/null || echo 108)

    vbat_uv=$(( vbat_raw * 1250 ))
    vsys_uv=$(( vsys_raw * 1250 ))
    vbus_uv=$(( vbus_raw * 6250 ))
    ibus_ua=$(( ibus_raw * 2500 ))
    ibat_ua=$(( ibat_raw * 2500 ))
    temp_jc_c=$(( ((temp_raw - 80) * 105) / 100 ))

    # Always enforce hardware constant-charge-voltage ceiling (VOREG).
    # With FSLP=0 and VOREG=3.90V, MT6360 runs in NVDC power-path mode:
    # VBUS powers VSYS directly while keeping battery idle around ~3.90V (~55-60% SoC).
    if [ -w "$CHG/constant_charge_voltage" ]; then
      cur_cv=$(cat "$CHG/constant_charge_voltage" 2>/dev/null || echo 0)
      if [ "$cur_cv" -ne "$V_CV_UV" ]; then
        echo "$V_CV_UV" > "$CHG/constant_charge_voltage" 2>/dev/null || true
      fi
    fi

    # Emergency clean poweroff if external power is gone and battery is critically low
    if [ "$vbat_uv" -gt 2000000 ] && [ "$vbat_uv" -le "$V_CRIT_UV" ] && [ "$vbus_uv" -lt 4000000 ]; then
      ${pkgs.util-linux}/bin/logger -t battery-guard \
        "CRITICAL vbat=''${vbat_uv}uV vbus=''${vbus_uv}uV -> poweroff"
      ${pkgs.systemd}/bin/systemctl poweroff
      exit 0
    fi

    # IMPORTANT MT6360 driver quirk (drivers/power/supply/mt6360_charger.c):
    # - Reading `online` returns external VBUS presence (CHRDET_EXT), NOT sleep state.
    # - Writing `online` toggles FSLP (Force Sleep: 0 -> FSLP=1 sleep, 1 -> FSLP=0 active).
    # Therefore we MUST detect actual sleep/paused state from `status`:
    # when VBUS is present (online=1), FSLP=1 reports "Not charging", while
    # FSLP=0 reports "Charging" or "Full" (NVDC power-path active).
    vbus_present=$(cat "$CHG/online" 2>/dev/null || echo 0)
    chg_status=$(cat "$CHG/status" 2>/dev/null || echo "Unknown")
    is_paused=0
    if [ "$vbus_present" = "1" ] && [ "$chg_status" = "Not charging" ]; then
      is_paused=1
    fi

    reason=$(cat "$STATE_FILE" 2>/dev/null || echo "unknown")

    if [ "$vbus_present" = "1" ] && [ "$vbus_uv" -ge 4000000 ]; then
      if [ "$temp_jc_c" -ge "$T_STOP_C" ]; then
        echo "thermal" > "$STATE_FILE"
        if [ "$is_paused" -eq 0 ] && [ -w "$CHG/online" ]; then
          echo 0 > "$CHG/online" 2>/dev/null || true
          sleep 1
          ${pkgs.util-linux}/bin/logger -t battery-guard \
            "PAUSE charger (thermal): temp_jc=''${temp_jc_c}C vbat=''${vbat_uv}uV"
        fi
      elif [ "$vbat_uv" -ge "$V_STOP_UV" ]; then
        # Battery was charged above ceiling (e.g. before boot): pause buck once to bleed down
        echo "overvoltage" > "$STATE_FILE"
        if [ "$is_paused" -eq 0 ] && [ -w "$CHG/online" ]; then
          echo 0 > "$CHG/online" 2>/dev/null || true
          sleep 1
          ${pkgs.util-linux}/bin/logger -t battery-guard \
            "PAUSE charger (overvoltage bleed): vbat=''${vbat_uv}uV temp_jc=''${temp_jc_c}C"
        fi
      else
        if [ "$is_paused" -eq 1 ] && [ "$temp_jc_c" -le "$T_START_C" ] && [ -w "$CHG/online" ]; then
          # For overvoltage bleed, wait until battery drops to V_START_UV (hysteresis).
          # For thermal pause or unknown post-boot state, resume as soon as safe (< V_STOP_UV).
          if [ "$reason" != "overvoltage" ] || [ "$vbat_uv" -le "$V_START_UV" ]; then
            echo 1 > "$CHG/online" 2>/dev/null || true
            echo "none" > "$STATE_FILE"
            sleep 1
            chg_status=$(cat "$CHG/status" 2>/dev/null || echo "Unknown")
            ${pkgs.util-linux}/bin/logger -t battery-guard \
              "RESUME power-path/charging (from=''${reason}): vbat=''${vbat_uv}uV temp_jc=''${temp_jc_c}C status=''${chg_status}"
          fi
        elif [ "$is_paused" -eq 0 ]; then
          echo "none" > "$STATE_FILE"
        fi
      fi
    fi

    # Refresh status after any transition
    chg_status=$(cat "$CHG/status" 2>/dev/null || echo "Unknown")
    is_paused=0
    if [ "$vbus_present" = "1" ] && [ "$chg_status" = "Not charging" ]; then
      is_paused=1
    fi
    reason=$(cat "$STATE_FILE" 2>/dev/null || echo "none")

    printf "ts=%s vbat_uv=%s vsys_uv=%s vbus_uv=%s ibus_ua=%s ibat_ua=%s temp_jc_c=%s vbus_present=%s paused=%s reason=%s status=%s cv_uv=%s\n" \
      "$(date -Iseconds)" "$vbat_uv" "$vsys_uv" "$vbus_uv" "$ibus_ua" "$ibat_ua" "$temp_jc_c" \
      "$vbus_present" "$is_paused" "$reason" "$chg_status" \
      "$(cat "$CHG/constant_charge_voltage" 2>/dev/null || echo ?)" \
      > "$STATUS_FILE"
  '';
in
{
  options.services.iiif150.batteryGuard = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable 24/7 Li-ion battery voltage ceiling and thermal guard for MT6360.";
    };

    chargeVoltageUv = lib.mkOption {
      type = lib.types.int;
      default = 3900000;
      description = "Hardware constant charge voltage (VOREG) ceiling in microvolts (MT6360 min is 3900000 uV).";
    };

    stopVoltageUv = lib.mkOption {
      type = lib.types.int;
      default = 3980000;
      description = "Pause charger (FSLP=1) to gently bleed down if VBAT reaches this threshold in microvolts.";
    };

    startVoltageUv = lib.mkOption {
      type = lib.types.int;
      default = 3880000;
      description = "Resume NVDC power-path/charging (FSLP=0) once overvoltage bleed reaches this threshold in microvolts.";
    };

    stopTempC = lib.mkOption {
      type = lib.types.int;
      default = 45;
      description = "Pause charger if MT6360 charger IC junction temperature (temp_jc) reaches this value in Celsius.";
    };

    startTempC = lib.mkOption {
      type = lib.types.int;
      default = 40;
      description = "Resume charger once MT6360 charger IC junction temperature drops to or below this value in Celsius.";
    };

    criticalVoltageUv = lib.mkOption {
      type = lib.types.int;
      default = 3350000;
      description = "Gracefully power off when unplugged (VBUS < 4V) and VBAT falls to or below this value in microvolts.";
    };

    intervalSec = lib.mkOption {
      type = lib.types.int;
      default = 60;
      description = "Polling interval in seconds.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.iiif150-battery-guard = {
      description = "IIIF150 R2022 24/7 battery voltage & thermal guard (MT6360)";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = batteryGuard;
      };
    };

    systemd.timers.iiif150-battery-guard = {
      description = "Run IIIF150 battery guard periodically";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "15s";
        OnUnitActiveSec = "${toString cfg.intervalSec}s";
        Unit = "iiif150-battery-guard.service";
      };
    };
  };
}
