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

## Check on a live desktop

| Report | Automated coverage | What still needs confirmation |
|---|---|---|
| [#7 Idle Codex helpers](https://github.com/Kit3713/AgentMeter/issues/7) | Synthetic process trees exclude direct desktop helpers while retaining nested runners. | With Codex open and no recent activity, check that helper processes alone do not raise the active estimate. During the next task, check that the session appears. |
| [#8 Tray relaunch](https://github.com/Kit3713/AgentMeter/issues/8) | The IPC test asks an existing dashboard to show itself. | Close the window to the tray, then launch from Start. The same window should return with only one AgentMeterDesktop.exe in Task Manager. |

The [Qt tests](main.cpp) use synthetic records. For a remaining problem, include the build, Windows version, display scale, steps and expected result in the linked issue. Remove account details, session IDs, paths and prompts from screenshots.
