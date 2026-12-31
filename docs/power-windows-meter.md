# Windows whole-system input power

The Windows reporter first checks for valid battery discharge. Otherwise
it can read a compatible hardware input meter through the Windows Power
Meter Interface (PMI). A number next to a CPU, GPU, power supply or named
energy rail cannot establish the computer's total power. A controller uses
the selected reporter's evidence and never substitutes its own hardware.

## What qualifies

1. Enumerate only present, local `GUID_DEVICE_POWER_METER` interfaces. Open
   them for reading as the current user. The reporter uses the installed PMI
   driver without elevation, configuration changes, tracing or a shell.
2. Check the [metered hardware list](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_metered_hardware_information)
   before requesting power. Windows represents a system meter with a null
   device list. Require a successful v1 reply with zero devices and an
   explicit empty list. Skip meters with named devices. A failed request or
   malformed list leaves the scope unknown. At the firmware level,
   [ACPI 6.6 §10.4.8](https://uefi.org/specs/ACPI/6.6/10_Power_Source_and_Power_Meter_Devices.html)
   identifies the system bus as the sole device for a system meter.
3. Require exactly one eligible input meter. Its
   [capabilities](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_reported_capabilities)
   must support measurement in milliwatts. Skip output and discharge-only
   meters. Reject ambiguous coverage. Recheck the selected scope after reading.
4. Require a known sampling period and averaging interval of 1–95,000 ms,
   within the collector's maximum observation interval. For fixed averaging,
   the advertised minimum and maximum are equal. Otherwise the
   [configured average](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_measurement_configuration)
   must fall within the meter's stated bounds. Settings remain unchanged.

The [user-mode PMI requests](https://learn.microsoft.com/en-us/windows-hardware/drivers/powermeter/power-meter-interface)
use the v1 wire layout in `km/pmi.h` from the
[Microsoft Windows Driver Kit](https://www.nuget.org/packages/Microsoft.Windows.WDK.x64/10.0.28000.3231).
The app needs only the standard Windows SDK. A WMI class, a performance
counter named Power Meter or a zero reading does not prove that hardware
is present and measuring the whole machine. The separate
[Energy Meter Interface](https://learn.microsoft.com/en-us/windows-hardware/drivers/powermeter/energy-meter-interface)
can describe individual rails whose contributions overlap.

## Units and limits

[CurrentPower](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_measurement_data)
is measured in milliwatts. Divide by 1,000 to get watts. Accept positive
values up to 250,000 W. Zero, the all-ones error sentinel, unsupported
hardware, denied access and timeouts leave the measurement unavailable.
A separate model may still supply an explicitly estimated total.

For example, a synthetic 92,374 mW reading yields 92.374 W. Across 15
covered seconds, estimated energy is 92.374 × 15 / 3,600 ≈ 0.3849 Wh.
The firmware average describes the reading. Energy uses observed elapsed
time. Successive windows can overlap and firmware can return the same
value within its sampling period. PMI supplies no acquisition timestamp.
The reporter records the observation time. Accuracy, conversion losses
and whether input includes charging depend on the meter's physical
boundary. The reading cannot establish utility billing or process watts.
AI shares remain estimates within the host total.

On battery, [Windows battery state](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-system_battery_state)
must indicate a present, discharging battery with external power and
charging both off. Interpret the 32-bit rate as signed milliwatts. A
negative rate gives −rate / 1,000 W, accepted from 0.01 to 1,000 W. The
two sources are never added.

## Cost and verification

Discovery is bounded to eight local interfaces and 8,192 UTF-16 code
units. A successful empty inventory suppresses repeat discovery for 60
seconds. No readings or device identifiers are cached by this adapter.
The collector allows one native lookup and waits up to 100 ms inside
the shared 150 ms Windows sensor budget. On timeout it requests
[cancellation](https://learn.microsoft.com/en-us/windows/win32/api/ioapiset/nf-ioapiset-cancelsynchronousio)
and drops the result. A slow driver retains its worker until it returns.
No additional jobs queue behind it.

The portable fixture passed in debug and optimized builds. It covers
component-only and multiple meters, changed scope, truncated and echoed
replies, denied access, invalid timing, unit conversion and error sentinels.
The v1 field offsets, sizes, flags and read codes were checked against
the Microsoft header for x64 and ARM64. These checks verify interpretation.
Calibration requires a machine with a supported meter and a reference
instrument at the same electrical boundary.

```sh
clang -std=c11 -Wall -Wextra -Werror -ISharedCore/include Tests/WindowsSystemPower.c -o windows-power-fixture
./windows-power-fixture
```

The optional Windows-only smoke check displays a single reading or
unavailability. Use it only on the computer being measured.

```powershell
clang -std=c11 -Wall -Wextra -Werror -ISharedCore/include Tests/WindowsSystemPowerNative.c SharedCore/WindowsSystemPower.c -o WindowsSystemPowerNative.exe -lcfgmgr32
if ($LASTEXITCODE) { exit $LASTEXITCODE }
.\WindowsSystemPowerNative.exe
```
