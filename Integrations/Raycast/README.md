# AgentMeter for Raycast on Mac

Open **Check AgentMeter** to see waiting agents and expired timers first. The computer and view selector also offers **Allowances**, **Build Load**, **Local AI** and **Fleet Coverage**. Search filters the displayed rows. Press **⌘R** to read the saved report again.

This is a local developer extension. The two commands have been compiled and tested with synthetic inputs. Installation in Raycast and a check against a signed AgentMeter release still need verification. The manifest uses a local author label. There is no Raycast Store release.

## Prepare the extension

Use a Mac running Raycast and a signed AgentMeter release that includes `agentmeter glance`. Install AgentMeter in Applications or your home Applications folder. AgentMeter needs a collector or an existing Fleet report to supply readings. The extension does not start a collector.

To check the source, use Node 24 and npm from the repository root. The pinned Raycast SDK requires Node 22.22.2 or newer. Dependency installation fetches public packages.

```sh
cd Integrations/Raycast
npm ci --ignore-scripts --no-audit --no-fund
npm run typecheck
npm test
npm run build
```

The build writes to `dist/` without importing or publishing the extension. The tests use generated reports and simulated signature checks. No installed app, account or device is needed.

To **import into your own Raycast**, run `npm run dev` from that folder. Raycast may require developer sign-in. After the first successful build, stop the watcher with Control-C. Search Raycast for **Check AgentMeter**. Manage or remove the extension in Raycast Settings → Extensions. [Raycast development commands](https://developers.raycast.com/information/developer-tools/cli) · [Raycast setup](https://developers.raycast.com/basics/getting-started)

## Pick the computer

- **This Mac** is the default. Open extension preferences to set **Saved Computer** to an existing AgentMeter Fleet nickname such as `builder`. The picker then offers that computer in addition to this Mac and Fleet. Set **Default Computer** to change the opening selection.
- **Fleet** includes this Mac and uses AgentMeter’s authorized aggregate. A headless reporter works through the same saved reports as the dashboard. Missing, stale and revoked readings stay unavailable. **Partial coverage** and **Verified waits** indicate that some machines could not supply a complete measurement.
- **Show AgentMeter in Menu Bar** starts disabled. Enable it in Raycast, choose **Menu Bar View** in extension preferences, then run the command. Click the gauge for a fresh look at the cache. The menu lists up to four allowance windows. Choose **Allowances** to inspect all reported windows. The persistent icon carries no numbers. Raycast loads the command when you open its menu, so no polling interval is needed. [Menu bar lifecycle](https://developers.raycast.com/api-reference/menu-bar-commands)

Each allowance shows a separate five-hour or seven-day balance and reset. A forecast is the estimate saved by AgentMeter. **Early** flags limited evidence. **Budget** is the percentage points per hour available until reset. The extension removes expired values while open. Windows process transfers and estimated power keep their specific labels.

## Local execution and privacy

The only reading command is `glance --preset … --json` with an optional saved nickname or Fleet selector. Each request verifies the fixed app bundle and helper using macOS Developer ID requirements, then invokes the helper by absolute path with bounded output, a timeout and a minimal environment. Repeated reads coalesce within a command. There is no shell, user-specified executable, PATH search, telemetry, SSH request, provider login or timer action.

Raycast stores the extension preferences, including your chosen nickname. The extension sends no reports to another service and writes no reading history. People viewing your screen can see computer nicknames and summary values. Pressing refresh rechecks saved access and data. Changes made elsewhere become visible on the next read or expiry.
