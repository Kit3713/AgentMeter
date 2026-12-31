# System power and estimated AI energy

[How attribution works](audit-power.md) · [Calculation errors and bounds](audit-power-errors.md) · [Measurement audit](measurement-audit.md)

Open **Performance** to see system watts, the estimated share linked to AI, and the last observed intervals. The computer picker changes the source. **Local AI** shows the local runtime share and links back to Performance. In **Usage → Costs** you can set [monthly electricity and energy goals](finance.md#which-energy-counts).

**Watts describe a rate. Watt-hours describe an amount.** A 60 W computer observed for 20 minutes contributes 20 Wh. If 15 W were linked to AI throughout those observations, the AI estimate is 5 Wh. Missing minutes add nothing to the measured duration. They can conceal additional energy. At a rate of $0.20/kWh, 5 Wh costs about $0.001.

## Reading the breakdown

| Line | What it includes |
|---|---|
| System | A qualifying system meter or a battery discharge reading when available, otherwise a model of the computer. |
| AI share | Estimated work by linked local runtimes, other AI clients and children combined. |
| Local AI | Direct local-capable runtimes. An idle process is not proof of inference. A service-only estimate can include that service's descendants. |
| Other AI clients | The work a cloud client or desktop tool does on this computer. The provider's hardware is outside the estimate. |
| Child processes | A shell, compiler, test or helper associated with an observed AI ancestor. Children of local runtimes also count in the Local AI tab's combined number. |
| Other system | Baseline power and activity that could not be attributed to the linked processes. |
| Linked CPU energy rate | The included portion obtained from paired macOS task energy counters. It already contributes to the AI total. |
| Hardware and services | Device, package and service readings can overlap. Never add these rows to the system total. |

A confirmed empty process survey can show a measured absence of linked processes. A warm-up, unreadable counter, partial survey or missing driver has a different meaning. If a category cannot be separated from an unknown contribution, a dash can replace the breakdown while the system reading stays visible. A watcher can miss a subprocess that starts and exits between polls.

## Where watts come from

- **Whole-system channel.** On supported Apple silicon, a read-only check of Apple SMC `PSTR` supplies system load. It excludes the separate battery charging figure. On AC, [Linux](power-linux-meter.md) and [Windows](power-windows-meter.md) can expose whole-system meters. The reporter verifies their scope. A meter can be absent even on a computer with a GPU power reading. [Source selection](audit-power.md#observation-boundary) explains the units and differences.
- **Battery discharge.** On battery, AgentMeter checks discharge status and validated rate fields using [Apple IOKit](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/IOKit/pwr_mgt/IOPMPowerSource.h), [Windows battery state](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-system_battery_state) or [Linux power supplies](https://docs.kernel.org/power/power_supply_class.html). Charging, an external supply or ambiguous units disqualify the reading. Battery discharge and AC wall draw can differ.
- **Device and package evidence.** Where supported, readable [Linux energy counters](https://docs.kernel.org/power/powercap/powercap.html) supply CPU-package watts. A changed, wrapped or missing counter breaks the interval. An [AMD chip reading](https://docs.kernel.org/6.16/gpu/amdgpu/thermal.html) can already include CPU work. The model takes the larger of this reading and the CPU-based estimate, which can understate separate devices. An active discrete [NVIDIA board](https://docs.nvidia.com/deploy/nvml-api/latest/api/group__nvmlDeviceQueries.html) can add a separate domain. Device eligibility and counter visibility depend on the OS and driver. A low utilization percentage does not make an idle board draw zero.
- **Calibration.** Enter measured idle and full CPU-load watts as a pair with the discrete GPU idle. Use comparable power modes. The difference sets the CPU range. If a separate GPU contributes, only its modeled active component can increase the calibrated total. Changes affect future observations.
- **Generic fallback.** This low-confidence estimate uses 5 W plus 0.25 W per GiB of memory, capped at 128 W of memory allowance. It adds a nominal 4 W per logical processor up to 1,024, scaled to measured system CPU utilization. The 4 W assumption follows a [documented generic fallback](https://docs.codecarbon.io/3.3/explanation/methodology/). The remaining constants are AgentMeter heuristics. Without board evidence, a visible GPU busy percentage can scale a proxy of half the CPU range up to 120 W. A CPU package that can already include graphics is kept separate. No model here is validated for billing or guaranteed accurate for a particular device.

When the Mac supplies paired task energy, AgentMeter converts the increase to watts and includes it once. Remaining processes receive a fraction of the active CPU budget based on measured CPU time. A supplied calibration reserves idle power even on battery. GPU time can overlap. The divisor uses the larger of observed busy time and all linked GPU time so competing processes cannot claim the same budget twice. When the OS reports board power without a matching process counter, that energy stays unassigned. The whole allocation is capped by the host estimate after reserving baseline power. All AI shares are estimates, including with task accounting or battery evidence. A single active process does not receive the computer’s entire discharge.

Linux service measurements use allowlisted cgroup totals when readable by the ordinary reporter. A service can include processes already counted elsewhere. The largest measured service is reported separately. It can supply a partial runtime estimate only when no user process was linked. It never adds on top of a linked process total.

## History and Fleet

```sh
agentmeter power --json
agentmeter power --sample --json
agentmeter power --since 24h --details --json
agentmeter power --machine studio --json
agentmeter power --fleet --json
agentmeter manage inspect studio impact --since 7d --details --source live --json
```

The reporter stores an interval-weighted power sample with each new resource window. New variable intervals can also retain a bounded set of timing details in the local archive. Old or incomplete windows use their observed mean at a query edge. Calendar boundaries clip the interval, duplicate seconds count once and earlier archives retain their original data. Gaps are never multiplied into a full day. A graph uses a smaller set of points. The energy calculation uses covered time independently.

A direct dashboard snapshot includes current numeric readings and, where recorded, the preceding hour of energy. Managed historical detail requires an Insights grant. Older reporters omit the fields. Offline snapshots can describe the last observation and stay out of current totals. Each machine supplies its own calibration and data. Personal rates and costs require separate permissions.

Use [watchdogs](watchdog-timers.md) to observe sustained estimated watts. These rules cannot throttle a process or charge a fee.

### When watts are missing

The collector needs consecutive readings for a rate. Startup, sleep, a clock change or an interval longer than 95 seconds can break the pair. A missing sample contributes no energy. Check the number of current hosts before comparing Fleet totals. Check the time and duration of the sample before comparing power on two machines.

Starting with 0.9.1, the dashboard identifies an unpaired reading. The next valid power pair can refresh the CLI cache early, including with reduced disk writes enabled. This does not fill the gap or change old measurements. An older reporter may still omit power entirely.

For `agentmeter power --fleet --json`, an unavailable row has `fresh: false`, `source: "unavailable"` and an explanation in `reason`. When the snapshot is readable, consult `observationSource`, `asOf`, `ageSeconds` and `sampleSeconds` for its origin, time, age and duration. A missing snapshot has no invented timestamp. The same fields are available to the agent plugins through the Fleet power tool.
