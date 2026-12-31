# Update Center

Choose **This computer** in the dashboard and open **Diagnostics → Update Center**. Review the version, package name and SHA-256 value before confirming the download. The update runs on the computer that owns the installation. AgentMeter keeps the current app running while you review the package.

## Check one program or the whole machine

Open the card for AgentMeter or expand a detected tool. **Check all** contacts the nine public release sources from the viewing computer after review. Use an individual check to contact just that publisher. Each source keeps its own last success and failure. An unavailable source remains visible. A successful check for one tool cannot refresh another tool’s age.

```sh
agentmeter update --all --json
agentmeter update --tool codex --refresh
agentmeter update --machine studio --all --inspect --json
agentmeter update --machine studio --tool ollama --refresh --json
```

`--inspect` requests available inventory without checking publishers. A direct shared report can identify the remote AgentMeter release. The full installed-tool inventory needs an authorized Insights report. Historical versions do not count toward current updates. See [installation evidence and publisher sources](developer-system.md).

Check a third-party tool’s release channel and follow the publisher guide on its machine. The viewer never runs package managers or replaces tools. For a specific available version, set it aside for 24 hours. This only affects the update list in this viewer, for the selected installation and version. A newer version appears normally. The setting does not schedule a notification.

```sh
agentmeter update --machine studio --defer ollama --version VERSION
agentmeter update --machine studio --defer ollama --version VERSION --apply
agentmeter update --machine studio --restore ollama --version VERSION
agentmeter update --machine studio --restore ollama --version VERSION --apply
```

## Check AgentMeter from the CLI

`agentmeter update` works offline by default. It reads a local release check less than 24 hours old. An unchecked or expired result means the installed version has yet to be compared with a recent release.

```sh
agentmeter update
agentmeter update --refresh
agentmeter update --json
```

`--refresh` asks GitHub for the [latest stable AgentMeter release](https://github.com/Kit3713/AgentMeter/releases/latest) and saves the result locally. For an available update, the text report prints the full download command. The JSON report includes `version`, `asset` and `sha256`. Use the exact version and 64-character checksum from that review.

```sh
agentmeter update --version VERSION --sha256 DIGEST --apply
```

Applying fetches the release information again. If the version or checksum changed, review the new release before proceeding. AgentMeter downloads the matching package into a new private folder, checks the file against the [digest GitHub publishes for that release asset](https://docs.github.com/en/rest/releases/assets), and discards failed downloads. A missing digest or unsupported platform prevents the download.

**Verified** means the package passed the checks below. Installation still requires your action. The result includes the local path so you can continue if the file manager or installer is unavailable. After restarting, check the installed version with `agentmeter update --json`.

## Resume or remove a saved download

Review **Download history** on the computer that downloaded the package. It retains up to ten recent local receipts. A verified package can be checked again without another download. A missing, changed, superseded or active package may be unavailable for some actions. Downloads made without a receipt stay untouched.

```sh
agentmeter update --history
agentmeter update --resume ID
agentmeter update --resume ID --apply
agentmeter update --discard ID
agentmeter update --discard ID --apply
```

Use the ID in the local history and read the preview before applying. Resume checks the current release and saved files again. Discard affects only a matching saved download. Neither grants a remote installation permission.

## Finish on this computer

| Installation | What happens after verification |
| --- | --- |
| Mac, Apple silicon, `/Applications/AgentMeter.app` | AgentMeter opens the signed PKG in Apple Installer. Quit AgentMeter when ready and complete the standard installation. The CLI helper inside this app uses the same installer. |
| Mac, Apple silicon, `~/Applications` or another app folder | AgentMeter verifies the app ZIP, extracts it privately and shows the checked app in Finder. Quit the running copy and replace it in its existing folder. This keeps a per-user installation in place. |
| Standalone Mac CLI | The verified app contains `Contents/Helpers/agentmeter`. Place the app in its intended folder and point your launcher to that helper. |
| Windows x64 desktop | The Setup EXE is unsigned. AgentMeter selects the file in Explorer. Review the Windows warning. Right-click the AgentMeter icon in the system tray and choose **Quit** before starting Setup. Closing the dashboard may leave it running in the tray. |
| Windows x64 CLI | The ZIP is unsigned. Review Windows warnings and extract the entire package into a separate directory before switching launchers. |
| Linux x86-64 desktop | The AppImage is unsigned. Review the file, mark it executable, then quit the old app and launch the new one. |
| Linux x86-64 CLI | The tarball is unsigned. Extract the whole package into a separate directory and select its launcher. Keep the old directory for recovery. |

On Mac, the installer must have a trusted Developer ID Installer signature from the AgentMeter team. The app ZIP must contain the expected bundle, release version and signed CLI helper. AgentMeter verifies the Developer ID Application signatures and checks the package or application with [Gatekeeper](https://developer.apple.com/library/archive/technotes/tn2206/_index.html).

On Windows and Linux, a matching checksum confirms that the file matches the reviewed release. These packages have no publisher signature. AgentMeter marks Windows downloads with their [internet zone of origin](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-attachmentmanager). If the destination cannot preserve this information, the update stops. Keep your operating system's security checks enabled.

## Managed machines

A selected machine can report its installed version with Insights access. Checking versions never installs software on a peer. The local `update` command is separate from `index update`, which imports usage history.

Managed Linux x86-64 CLI installations also support [approved, side-by-side release slots](fleet-management.md#approved-linux-headless-updates). The machine owner stages and approves both complete packages locally. A controller with the administrator role and an explicit `update` grant can preview a launcher switch with `agentmeter manage preview HOST activate VERSION`. Applying that review changes the next launch. Existing processes continue on their current version.
