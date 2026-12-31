# Linux ACPI system power

The collector uses the Linux ACPI power meter when the kernel exposes a
single meter covering the whole machine. A managed reporter reads its own
hardware. Rendering a saved observation never probes the controller.

## Evidence

The driver must expose an `ACPI000D` device with a `power_meter` channel and
`power1_is_battery = 0`. Its `measures` directory must have exactly one
entry whose ACPI namespace path is the system bus, `\_SB` (also spelled
`\_SB_` with padding). This is the system scope defined by ACPI section
10.4.8. The Linux bus identifier alone can also designate the thermal zone.
[ACPI 6.6 power meters](https://uefi.org/specs/ACPI/6.6/10_Power_Source_and_Power_Meter_Devices.html)
and [Linux ACPI enumeration](https://github.com/torvalds/linux/blob/master/drivers/acpi/scan.c).

The reader checks the ACPI and platform driver directories. It supports
attributes on the ACPI device or a single hwmon child and rechecks the
channel and scope after sampling. It skips component meters, PSys domains
and generic hwmon readings. Multiple system meters, an unknown scope or a
failed power read leave system watts unavailable.
[Linux meter interface](https://docs.kernel.org/hwmon/acpi_power_meter.html),
[legacy implementation](https://github.com/torvalds/linux/blob/v6.12/drivers/hwmon/acpi_power_meter.c),
[hwmon implementation](https://github.com/torvalds/linux/blob/v6.16/drivers/hwmon/acpi_power_meter.c)
and [platform implementation](https://github.com/torvalds/linux/blob/master/drivers/hwmon/acpi_power_meter.c).

## Units and limits

Firmware reports milliwatts. The driver multiplies by 1,000 to expose
`power1_average` in microwatts. AgentMeter divides by 1,000,000 to get
watts. A reading of 42,123,000 µW gives 42.123 W. If that average represents
10 observed seconds, the estimated energy is 42.123 × 10 / 3,600 =
0.1170083 Wh. Never add CPU or GPU power to the reading.

Accepted readings are positive whole milliwatts up to 250,000 W. An
available `power1_average_interval` must be 1–95,000 ms. Missing interval
data stays unknown. This describes firmware averaging. The collector uses
its own elapsed time for energy. Averaging windows can overlap, the kernel
can cache firmware values and the interface provides no acquisition
timestamp. Firmware determines the electrical boundary and accuracy.
This reading cannot establish wall consumption or the share used by AI.

The collector runs unprivileged, skips isolated profiles and limits
discovery to eight ACPI meter devices. Each directory scan is bounded to
96 reads and each attribute to 64 bytes. One outstanding worker has a
30 ms polling budget. Late results are discarded. The adapter exports only
watts and the optional averaging interval. Tests in
`Tests/Portable/LinuxSystemPowerTests.swift` use synthetic kernel data.
