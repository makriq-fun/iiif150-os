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

    SYS_ROOT=/sys
    RUN_ROOT=/run
    NTC_SCRIPT=${./battery-ntc.sh}
    log() { ${pkgs.util-linux}/bin/logger -t battery-guard -- "$*" || echo "$*" >&2; }
    poweroff_critical() { ${pkgs.systemd}/bin/systemctl poweroff; }

    ${builtins.readFile ./battery-guard.sh}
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
      type = lib.types.ints.between 3900000 4710000;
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
      type = lib.types.ints.positive;
      default = 60;
      description = "Polling interval in seconds.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.mod cfg.chargeVoltageUv 10000 == 0;
        message = "MT6360 chargeVoltageUv must be a multiple of 10000 µV.";
      }
      {
        assertion = cfg.startTempC < cfg.stopTempC
          && cfg.criticalVoltageUv < cfg.startVoltageUv
          && cfg.startVoltageUv < cfg.stopVoltageUv;
        message = "Battery guard requires startTempC < stopTempC and criticalVoltageUv < startVoltageUv < stopVoltageUv.";
      }
    ];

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
