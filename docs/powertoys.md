# AgentMeter in PowerToys Command Palette

**Developer preview only.** The 0.9.7 downloads exclude the unsigned PowerToys MSIX. Regular installation requires a trusted signed package or a Store release. Installing AgentMeter from Windows Setup or Scoop alone does not register a Command Palette extension.

To see readings now, open AgentMeter's tray menu and select [Widget and tray](widgets.md#on-windows-or-linux). For a separate Windows desktop skin, see [Rainmeter](../Integrations/Windows/Rainmeter/README.md).

## What the extension adds

The Windows x64 extension provides two [Command Palette Dock](https://learn.microsoft.com/windows/powertoys/command-palette/dock) bands and a searchable AgentMeter command. The summary shows the chosen preset. The plan band shows up to four windows with the least allowance remaining. Select a band item to open the list of measurements and reset times.

## Setup once a trusted package is available

1. Install AgentMeter on the same Windows account using [Windows Setup or Scoop](installation.md). Run the app and let it save a reading. Set up Fleet first if you want other machines.
2. Use a current [PowerToys](https://learn.microsoft.com/windows/powertoys/install) version with Command Palette and Dock support. Enable Command Palette in PowerToys.
3. For a signed x64 MSIX, open it in Windows App Installer, verify the publisher and choose **Install**. If Windows cannot verify the publisher, stop. Leave Windows protections enabled.
4. Open Command Palette, reload extensions if necessary and search for **AgentMeter**. Open **AgentMeter display settings** to choose the computer, summary preset and plan windows.
5. In Command Palette settings, enable **Dock**. Right-click the Dock background, choose **Edit Dock**, then **+**. Pick **AgentMeter summary**, **AgentMeter plan limits** or both. Save the layout. If a label is missing, enable **Show Titles** for that item in edit mode. Each monitor has its own Dock layout.

Windows and the PowerToys host control activation, text sizing, truncation and placement. The extension never takes keyboard focus to report a change. With the default shortcut, **Win+Alt+J** moves keyboard focus to the Dock. Use Command Palette search to see the complete list if your layout shows only icons.

### Choose what appears

| Setting | Effect |
| --- | --- |
| Computer | This computer, one managed machine by saved Fleet nickname, or Fleet including this computer. A nickname uses 1–32 ASCII letters, numbers, underscores or hyphens and starts with a letter or number. |
| Summary | Needs attention, plan limits, build activity, local AI or Fleet coverage. The preset changes emphasis. The computer selection sets the data scope. |
| Check saved readings | Every 15, 30 or 60 seconds while the host subscribes to a page or band. The default is 30 seconds. |
| Plan band | All windows, five-hour windows or weekly windows. The details page retains all windows supplied by the engine. |
| Quota logos | Brand to black and white, brand to gray, mint, sky, amber or high contrast. The depleted portion grows clockwise from twelve o’clock through the logo. A split Antigravity and Claude icon is one shared balance. |
| Show percentages | Show the remaining percentage beside each period label. Turn this off to see the current time estimate when the engine has enough history. At 10% or less the band also shows an exclamation mark. The detailed caption always includes the percentage. |

The subtitle includes scope, saved source, availability and observation age. **Partial** means some readings are missing. Missing values stay unknown. A quota reset or the shared engine's earlier expiry removes old values. A denied, stale or unavailable report displays a status, with no previous allowances carried forward. An older or headless reporter can show the subset its existing permissions and version supply. The band cannot enroll a machine or request new access.

**Refresh saved readings** restarts the local reader. It cannot ask a provider or reporter for new data. If a remote report is missing or old, refresh Fleet from AgentMeter and confirm the nickname, permissions and reporting status. A new machine profile may lack history. The plan band can be empty for local inference.

### Privacy and operation

The MSIX includes its own matching, headless AgentMeter CLI and .NET runtime. It does not install another desktop app or collector. Upgrading the desktop app alone does not change the reader inside the extension. The reader uses the standard signed-in user's AgentMeter cache. It never searches PATH, accepts executable locations, calls a shell or runs an arbitrary user command. Both bands and the detail page share one serialized, read-only `glance --json --watch` process. The subscription ends when the host detaches the last list or disposes the provider.

The settings live in the extension's own Windows app data. Changing a setting affects this extension only. The extension does not save samples, log CLI output, expose a network listener, install a background task or show notifications. Anyone looking at your Dock can see its labels. Hide titles, unpin the bands or disable the extension before sharing your screen if needed.

Windows process transfers may include file, network and device I/O. Power attributed to AI is estimated. See [measurement limits](measurement-audit.md) and [Fleet setup](../FLEET.md).

### Remove it

Right-click a pinned band and select **Unpin from Dock**. To remove both the extension and its bundled CLI, uninstall **AgentMeter for PowerToys** in Windows Settings → Apps → Installed apps. Reload Command Palette extensions. The main AgentMeter installation, saved history and Fleet grants remain separate.

## Maintainer build and checks

Use a clean x64 Windows build worker with .NET 10, PowerShell 7.3 or later, Python, LLVM, Visual Studio C++ tools and a Windows 10 or 11 SDK with MakeAppx. The build expects the current checkout's trusted `AgentMeter-CLI` staging directory from [the Windows packaging job](../Packaging/Qt/windows.ps1). Do not point it at an installed profile.

~~~powershell
pwsh -NoProfile -File Integrations/Windows/PowerToys/Build.ps1 -OutputDirectory "$env:RUNNER_TEMP/agentmeter-cmdpal"
~~~

The script checks the packaged reader on an empty synthetic home, exercises the Microsoft SDK provider and both bands in process, builds the shared quota renderer, includes notices and validates an MSIX round trip. It never deploys or signs the candidate. For a signing pipeline, pass `-Publisher` matching your verified certificate subject or Store identity and retain that identity across updates. Sign in the release pipeline and recompute the checksum after signing. [Microsoft's publishing guidance](https://learn.microsoft.com/windows/powertoys/command-palette/publish-extension) covers the distribution choices.

Portable protocol checks need only .NET 10.

~~~sh
dotnet run --project Integrations/Windows/PowerToys/Tests/Protocol.csproj
~~~

Before a public release, separately verify discovery and pinning in an actual Command Palette host, real logo and text updates, light and dark modes, multiple displays, keyboard access, host shutdown, stale and revoked reports, upgrades and uninstall. Compare the same scope with the main app for both Windows Setup and Scoop. These interactive checks are outside the headless CI contract.

[Source](../Integrations/Windows/PowerToys) · [Microsoft Dock API](https://learn.microsoft.com/windows/powertoys/command-palette/adding-dock-support) · [SDK package](https://www.nuget.org/packages/Microsoft.CommandPalette.Extensions/0.12.260812002)
