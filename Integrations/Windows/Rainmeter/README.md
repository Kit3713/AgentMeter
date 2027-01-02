# AgentMeter for Rainmeter

Keep the plan windows closest to their limits, build impact or Fleet coverage on a Windows desktop. The optional skin reads the same saved reports as `agentmeter glance`. It includes a private copy of the x64 reader and CLI. Use it with an existing AgentMeter desktop or headless installation that saves readings on this PC.

## Load the skin

1. Use [AgentMeter 0.9.7](https://github.com/Kit3713/AgentMeter/blob/v0.9.7/docs/installation.md) on Windows x64 with Rainmeter 4.5 or later. Keep the existing collector running. The skin includes its own .NET runtime.
2. Download [AgentMeter-Rainmeter-0.9.7-x64.zip](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-Rainmeter-0.9.7-x64.zip). This ZIP contains executable code. [Check its SHA-256](https://github.com/Kit3713/AgentMeter/blob/main/docs/widgets.md#verify-a-download) against `Companion-SHA256SUMS` before extracting.
3. Open the active Rainmeter **Skins** directory. Copy the single `AgentMeter` folder from the ZIP into it. Check that `Skins\AgentMeter\AgentMeter.ini` and `Skins\AgentMeter\@Resources` are side by side. Keep the CLI, runtime and artwork in place.
4. In Rainmeter **Manage**, choose **Refresh all**. Select **AgentMeter → AgentMeter.ini → Load**. Run Rainmeter as your ordinary user. The reader declines an elevated session.
5. To view one reporter, replace the single line in `AgentMeter/@Resources/Machine.txt` with its approved Fleet nickname. Use 1–32 English letters, digits, underscores or hyphens, starting with a letter or digit. Save as UTF-8 and refresh the skin. Addresses, installation IDs and command options are rejected. Choose **Machine**.

This is a manual ZIP. The [Rainmeter Skin Packager](https://docs.rainmeter.net/manual/distributing-skins/) creates a different format for `.rmskin` files. Unload the skin before removing its folder or replacing it with a new version. Save the nickname separately if you want to reuse it.

## Choose what to see

- **Plans** shows three windows per page in the order supplied by AgentMeter. Choose **Next** to cycle through the rest. The colored part of each logo and the filled strip represent the allowance left. Depletion starts at twelve o’clock and moves clockwise. Antigravity Gemini has its own logo. Antigravity Claude/GPT uses one split logo and one balance. Six swatches include high contrast. **%** toggles numeric balances beside known logos. Unrecognized providers always keep their number. Reset times use this PC’s clock. A recent estimate appears when available. Hover for the full label and estimate.
- **Build** preserves the source terms and units. Windows process transfers can include other I/O besides writes to storage. Estimated power remains labeled.
- **Local**, **Machine** and **All** change the source of Plans and Build. **Fleet** always covers the group including this PC. **Partial** means the listed values have incomplete coverage. Verified waits can cover fewer machines than the Fleet total.

To keep different defaults, edit only the first six settings under `[Variables]` in `AgentMeter.ini` and refresh the skin. The file lists all choices. Button changes last until the next reload. Set `Scale=1.25` or `1.5` for larger text. The skin is mouse-oriented. The CLI and dashboard provide keyboard and text alternatives.

## Refresh and privacy

The footer gives the observation time, age and state. **Refresh** asks for a new saved snapshot. Click **60s** for manual mode, or **Manual** to restore the one-minute interval. Persistent `Interval` choices are `0` for manual or `30`, `60` and `120` seconds. Loading the skin and choosing a scope, tab or page each request a snapshot, even in manual mode. Changing color or percentage visibility uses the current reading.

Every request starts the bundled reader once. It uses the built-in [RunCommand](https://docs.rainmeter.net/manual/measures/runcommand/) measure and a fixed `glance --preset … --json` query. No network request, background collector, custom Rainmeter plugin or service is added. Existing Fleet permissions apply. If reports stop, the current values disappear at their deadline, even in manual mode. Denied, expired and unavailable readings have their own states. The oldest evidence can set the deadline for the entire group. Revocation before that deadline becomes visible at the next successful cache check.

The selected nickname and readings can be seen by anyone looking at the desktop. Keep the skin in a trusted local directory. A Windows Documents folder may sync to cloud storage, including `Machine.txt`. Unload the skin before screen sharing. Never put a credential or private path in that file.

## Build and verify

From the repository root, use PowerShell 7.3+, .NET 10, Clang and Python 3.10+. The build expects the Windows x64 runtime pack in the local NuGet cache, normally available after building the Windows Widgets companion with the same SDK. No package feed is contacted by this script.

```powershell
./Integrations/Windows/Rainmeter/Build.ps1 -VerifyOnly
```

This compiles the x64 reader, validates synthetic CLI packets, parses the generated [String substitutions](https://docs.rainmeter.net/manual/measures/general-options/substitute/), checks stale and switched targets against the [UTC clock](https://docs.rainmeter.net/manual/measures/time/), and validates the shared artwork plus a disposable ZIP. All fixtures stay in the temporary build. The [Image](https://docs.rainmeter.net/manual/meters/image/) meters crop pre-rendered plan frames. Their one-point steps preserve separate empty and full states. Exact displayed text comes from the current reading. [Shapes](https://docs.rainmeter.net/manual/meters/shape/) provide the layout and controls.

On x64 Windows, after staging the release CLI with `Packaging/Qt/windows.ps1`, build the portable package with the following command.

```powershell
./Integrations/Windows/Rainmeter/Build.ps1 -CliDirectory ./AgentMeter-CLI -OutputDirectory (Join-Path $env:RUNNER_TEMP 'AgentMeter-Rainmeter')
```

The output contains `AgentMeter-Rainmeter-VERSION-x64.zip` and `.sha256`. The script checks each archived file against its source and leaves existing output untouched. It never loads Rainmeter or launches the bundled CLI. For final host acceptance use an isolated Windows test account and a synthetic cache. Check long nicknames at 100% and 150%, rapidly switch sources, let one report expire in manual mode, and unload while a request is in progress. Cross-compilation and the offline checks do not establish rendering in a particular Rainmeter version.
