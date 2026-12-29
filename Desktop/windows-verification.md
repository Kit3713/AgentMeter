# Windows regression checks

The seven reports below came from v0.4.5. [v0.4.8](https://github.com/Kit3713/AgentMeter/releases/tag/v0.4.8) shipped fixes. [v0.4.9 CI](https://github.com/Kit3713/AgentMeter/actions/runs/51511720115) tested the Qt dashboard at 100%, 125% and 150% scaling and exercised the installed Windows build.

## Covered by tests or screenshot review

| Report | Evidence | How to check on Windows |
|---|---|---|
| [#4 Memory and disk units](https://github.com/Kit3713/AgentMeter/issues/4) | The formatter tests expect 3.24 GB and 1.50 GB/s. | Compare AI memory on the dashboard and widget. Look for a single unit after the value. |
| [#5 Agents shortcut](https://github.com/Kit3713/AgentMeter/issues/5) | The dashboard test activates shortcuts after the first refresh. | Wait for the Agents count, press Ctrl+2, then Ctrl+1. Agents should reopen. Repeat from Ctrl+5. |
| [#6 Daily heading](https://github.com/Kit3713/AgentMeter/issues/6) | The provider test checks the first column after switching tabs. | Choose a provider and open Daily. The date column should read **Day**. |
| [#9 Checkbox visibility](https://github.com/Kit3713/AgentMeter/issues/9) | The [Windows preview](screenshots/windows-appearance.png) shows both states. | Open Settings → Appearance. Toggle **Hide CPU chart** and check that an outline remains when unchecked. Cancel to keep your settings. |
| [#10 Narrow cards](https://github.com/Kit3713/AgentMeter/issues/10) | The resize test attempts 490 px, checks the 660 px minimum and checks for horizontal overflow. | Narrow the dashboard until it stops. Cards should wrap into two columns and retain their units. |

## Physical desktop verification

| Report | Automated coverage | Observed on Windows 11 x64, build 26300 |
|---|---|---|
| [#7 Idle Codex helpers](https://github.com/Kit3713/AgentMeter/issues/7) | Synthetic process trees exclude direct desktop helpers while retaining nested runners. | The installed dashboard and a separate Mac controller both saw zero busy agents with Codex open, one during a desktop turn and zero after completion. The execution tree recorded one finished turn. |
| [#8 Tray relaunch](https://github.com/Kit3713/AgentMeter/issues/8) | The IPC test asks an existing dashboard to show itself. | Closing to the tray and relaunching from Start restored the Management page. The same single desktop process and writer lock remained. The CLI returned a fresh dashboard snapshot before and after. |

These observations are from December 27, 2026 UTC. The machine was upgraded in place from v0.6.1 using [the bce9b92 development installer](https://github.com/Kit3713/AgentMeter/actions/runs/52039144820/job/160903536271). Setup completed with the dashboard closed, preserved its Start shortcut and required no reboot. All 125 application files matched the build verified in CI. The desktop, CLI and registry reported the expected development version.

For #7, one local Codex desktop turn in an empty project produced two measured responses. Fresh input, recorded cache reads and output reconciled to the displayed total. Five read-only Mac refreshes covered two clock minutes. The task's shell command failed to resolve its per-user executable. A finished turn records the end of agent activity, independent of the command's outcome. The same isolated [Fleet checks](../Tests/fleet_management.py) passed separately over SSH and on the interactive desktop with the verified executable path. The test project remained empty. Neither check granted management rights on the live installation.

For #8, the earlier [13340e0 build](https://github.com/Kit3713/AgentMeter/actions/runs/52037458219/job/160898136613) was also exercised in a separate [test profile](../Tests/desktop_profile.md). The dashboard and CLI retained 60 synthetic local requests and 13,833 tokens through hiding and relaunching. Quitting that test profile left the regular dashboard running.

### Repeat the checks

1. Open Codex on the desktop. Check **Agents** and `agentmeter agents --compact --json` while idle, during an approved job and after it finishes. A completed job can remain in recent activity. Check `agentmeter tree --since 15m --json` for the turn state. Avoid recording private output.
2. Open Fleet → Management (Workspace → Management in 0.7.0). Record the single AgentMeterDesktop process and start time. Close the window normally with the tray available. Launch AgentMeter from Start and check the same window, process, collector lock and live CLI response. Exit the app through the tray only when finished.
3. Record the exact build and any observed differences. The [Qt tests](main.cpp) use synthetic records. For a remaining problem, include the Windows version, display scale, steps and expected result in the linked issue. Remove account details, session IDs, paths and prompts from screenshots.
