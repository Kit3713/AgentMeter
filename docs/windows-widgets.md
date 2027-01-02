# Windows 11 Widgets Board

**Developer preview only.** The 0.9.7 downloads exclude the unsigned Widgets MSIX. Installing the desktop app or CLI alone does not add AgentMeter to the Windows widget picker. Regular installation needs a trusted signed package or a Store release.

For readings today, open AgentMeter's tray menu and select [Widget and tray](widgets.md#on-windows-or-linux). For a skin with an adjustable refresh interval, see [AgentMeter for Rainmeter](../Integrations/Windows/Rainmeter/README.md).

## Requirements for a future signed package

The [provider](../Integrations/Windows/Widgets) targets Windows 11 x64 build 22621 or later with a working Widgets Board. Its separate MSIX includes the matching CLI and runtime. Keep your existing AgentMeter collector running. The provider adds no second collector, sign-in flow, startup job or periodic refresh.

## What a pin shows

With a trusted package installed, press **Win + W**, open the widget picker and add **AgentMeter overview** or **AgentMeter plan windows**. You can pin each card more than once. A new pin first asks which saved readings it may show. Choose **Local**, **Fleet** or **Customize**. Enter a short Fleet nickname such as `builder` to follow one machine, including a headless reporter. The special targets `@local` and `@fleet` select this computer and all reporting computers respectively.

![Synthetic preview of an AgentMeter overview pin](../Integrations/Windows/Widgets/Assets/Overview.png)
![Synthetic preview of two allowance windows](../Integrations/Windows/Widgets/Assets/Plans.png)

Use **Settings** to change scope or choose **Stop showing** to clear the saved choice. Removing a pin retires outstanding work. Medium and large cards show the host, coverage, observation time and age at refresh. The overview can focus on waiting agents, build impact, Local AI or Fleet coverage. Windows process transfers and estimated power keep their original labels.

The plans card displays two or four windows per page. **Next** pages through the current snapshot. Color indicates the remaining portion of the provider logo. The gradient spans the filled part of the strip. A standalone Antigravity window uses its own mark. A shared Antigravity/Claude window splits one mark. Choose monochrome or gray depletion, mint, sky, amber or high contrast. Percentages can appear beside the logos or on their own. Text alternatives include the remaining percentage. A current forecast can appear beside the reset time. The illustrations above are synthetic picker assets. The Board controls the actual rendering.

## Data and freshness

Only an opted-in pin requests a read when activated, refreshed or saved. The provider serializes requests, limits each to five seconds and accepts at most 16 KiB of JSON. It invokes only the packaged executable with validated arguments. Examples of the equivalent CLI queries follow.

~~~powershell
agentmeter glance --preset attention --json
agentmeter glance --preset quota --machine builder --json
agentmeter glance --preset fleet --fleet --json
~~~

No SSH connection, remote action, new grant or quota refresh is requested. Missing, denied or expired data clears numbers. A one-shot deadline discards the visible reading without polling. Windows owns the card cache and the selected nickname and appearance in each pin's custom state. Treat these summaries as visible to people who can see your board. No private alert text, account keys, command lines or file paths belong in the card.

The CLI reads the same owner's existing saved reports. Windows supports [merged AppData reads](https://learn.microsoft.com/en-us/windows/msix/desktop/desktop-to-uwp-behind-the-scenes). The [shared launcher](../Integrations/Windows/PowerToys/PackagedCli.cs) uses the original local app-data location and refuses a package-private profile that could hide those reports. If the desktop has never saved a reading, open it first. On a different Windows account, the first account's readings remain unavailable.

## Build and validation

Use x64 Windows, PowerShell 7.3+, .NET 10, Python 3.10+, clang and the Windows SDK with MakeAppx. Run the following in the existing Windows CI job after [Windows packaging](../Packaging/Qt/windows.ps1) stages `AgentMeter-CLI`. The output folder is separate from release downloads.

~~~powershell
./Integrations/Windows/Widgets/Build.ps1 -CliDirectory ./AgentMeter-CLI -OutputDirectory (Join-Path $env:RUNNER_TEMP 'AgentMeter-Widgets')
~~~

The build checks the [manifest](../Integrations/Windows/Widgets/AppxManifest.xml), picker assets, expiry, stale scope changes, controls, quotas and shared renderer. A separate Windows probe registers a transient random COM class, creates the provider, queries the customization interface and exercises the staged CLI in a marked synthetic profile. It never registers an MSIX. [MakeAppx](https://learn.microsoft.com/en-us/windows/msix/package/create-app-package-with-makeappx-tool) packs and unpacks the candidate and the script compares every staged file.

The resulting MSIX and SHA-256 are **unsigned QA artifacts**. They are outside the standard installer. For ordinary users, secure a Store identity, update the package name and matching identity check together, and use the approved publisher and submission route. Microsoft describes [packaged widget providers](https://learn.microsoft.com/en-us/windows/apps/develop/widgets/implement-widget-provider-cs) and [developer testing and Store distribution](https://github.com/microsoft/WindowsAppSDK-Samples/blob/main/Samples/Widgets/README.md). Do not change signing policy or enable Developer Mode for users.

Before announcing support, verify the signed package on a disposable Windows 11 desktop with synthetic reports. Compare all three scopes with the same account's unpackaged CLI. Confirm both picker entries, medium and large layout, light and dark themes, keyboard controls, inline images, saved settings after host restart, revocation on refresh, expiration and unpinning. The build probe cannot establish real Board activation, final layout, package-profile equivalence or Store acceptance.
