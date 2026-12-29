# R2022 battery temperature and USB power

Read the battery NTC once over USB without deploying or changing charger registers.

```bash
ssh root@10.150.0.2 'bash -s' < modules/battery-guard/battery-ntc.sh
```

Battery Guard also reports `ntc_raw`, `bif_raw`, `ntc_ohm` and `temp_ntc_c` in
`/run/battery-guard.status`. It reports `unknown` if the reference, sensor or
lookup fails. The charger protection thresholds still use the MT6360 junction
temperature (`temp_jc_c`, computed as `raw * 1.05 - 80 °C`, matching the MT6360
datasheet and `begonia-linux` patch 0205 where IIO reports `scale=1050` m°C and
`offset=-76.190476` LSB). Do not interpret that channel as cell temperature.

## Factory conversion

The R2022 stock Android kernel initializes a 10 kΩ NTC at 25 °C with a
24 kΩ pull-up to VBIF28. The stock battery conversion uses a separate
21-point resistance table from −40 through 60 °C. In the inspected stock
kernel Image the defaults are at offset 0xb21970, the voltage conversion at
0xb11738 and the table at 0x1aa3c2c. The stock device tree does not override
these values. Other board revisions and replacement batteries may differ.

MT6359 channels `batt_temp` and `bif_v` both use 12 bits and the same 5:2
divider on a 1.8 V ADC. Using the measured reference cancels this common
scale. The calculation is `R = 24000 × batt_temp / (bif_v − batt_temp)` in
ohms, followed by linear interpolation between adjacent table points.
For example, 630 and 2547 give 7887 Ω and approximately 31.6 °C.

This is an estimate based on factory data. It omits the stock driver's
current-dependent voltage correction and has not been checked against a
reference thermometer on the cell. The decimal place indicates display
resolution. No temperature offset was fitted to the charger IC reading.
Before using this estimate for charge control, compare it with independent
cell temperature readings at several stable temperatures.

## USB power check

On 2026-12-29, two USB-powered runs used 20 samples per phase for CPU 0
and 16 per phase for CPUs 0–2, about one sample per second. Each run
included idle, CPU load and recovery. The input current limit was 500 mA.
The controller stayed online and reported Full in all 108 samples.

| Phase | Samples | Median USB current | Median input power | Median MT6360 IBAT |
|---|---:|---:|---:|---:|
| Idle | 36 | 175 mA | 0.89 W | 0 mA |
| One A55 core | 20 | 280 mA | 1.41 W | 0 mA |
| Three A55 cores | 16 | 387.5 mA | 1.94 W | 0 mA |
| Recovery | 36 | 177.5 mA | 0.90 W | 0 mA |

USB input power is estimated from sequential ADC readings. The MT6360
IBAT channel read 0 or 2.5 mA (one ADC step). The MT6359 fuel-gauge raw
readings clustered around the 16-bit zero crossing. No signed current
scaling was assumed for that channel. Measured VBAT was 3.919–3.921 V
with a 3.900 V charger setpoint. The difference deserves an independent
voltage check before drawing conclusions about regulation accuracy.

The observations support USB supplying the added load within this range.
They cannot establish electrical isolation, exclude brief battery current
spikes or predict behavior when load exceeds the USB supply limit.
