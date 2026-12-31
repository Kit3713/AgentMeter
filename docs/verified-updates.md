# Update Center

Choose **This computer** in the dashboard and open **Diagnostics → Update Center**. Review the version, package name and SHA-256 value before confirming the download. The update runs on the computer that owns the installation. AgentMeter keeps the current app running while you review the package.

## Check one program or the whole machine

Open the card for AgentMeter or expand a detected tool. **Check all** contacts 28 fixed public release feeds from the viewing computer after review. A single-tool check contacts just that tool’s feeds. Grok CLI has three and Antigravity CLI has five. Other comparable tools have one each. The [0.9.3 release](https://github.com/Kit3713/AgentMeter/blob/v0.9.3/docs/verified-updates.md) used 22 sources. Opening the tab does not contact public catalogs. Each source keeps its own last success and failure. An unavailable source remains visible. A successful check for one tool cannot refresh another tool’s age.

```sh
agentmeter update --all --json
agentmeter update --tool codex --refresh
agentmeter update --machine studio --all --inspect --json
agentmeter update --machine studio --tool ollama --refresh --json
```

`--inspect` requests available inventory without checking publishers. A direct shared report can identify the remote AgentMeter release. The full installed-tool inventory needs an authorized Insights report. Historical versions do not count toward current updates. See [installation evidence and publisher sources](developer-system.md).

### Read the right version

- **Grok CLI** compares an installed 1.x release with the legacy channel. A 2.x installation uses the unified channel, which has a separate Windows feed. A newer major release on a different channel is a migration decision.
- **Antigravity** and **Antigravity IDE** each have their own Mac installer and version. **Antigravity CLI** (`agy`) has a separate updater. Its comparison uses the selected computer’s OS and processor. Missing evidence leaves the comparison unresolved.
- **Recheck version** requests an inventory. On a Mac, an explicit recheck can run a verified, signed `agy --version` under [restricted conditions](developer-system.md#check-the-antigravity-cli-on-a-mac). A managed recheck requires a live connection and additional permission for that step. A public release check alone leaves the launcher untouched.

```sh
agentmeter update --tool agy --inspect
agentmeter update --tool agy --refresh
agentmeter update --machine studio --tool grok --refresh --json
```

## Start a tool update

Select **Update…** on this computer or **Push update…** on a managed computer. Read the target, installed version and method, save work and confirm. A launch receipt means the updater was started. The publisher or package manager decides what can be installed and may change dependencies. **Recheck** the installed version after it finishes. A nonzero exit observed within 250 milliseconds is reported as a failed start. A later failure can still occur. A request can reserve a tool for 120 seconds, even if the start failed. Use **Recheck version** during this interval. A recheck does not extend it. Inspect an uncertain result before another attempt.

If a button says **Get installer…** or **Publisher guide**, it opens the publisher’s page on the viewer. Use the correct channel on the machine that owns the app. A shared-only connection cannot install a tool. The full row next to the button opens details.

| Method | Scope and verification |
|---|---|
| [Claude Code](https://code.claude.com/docs/en/setup), [Grok CLI](https://docs.grok.com/build/overview), [Antigravity CLI](https://antigravity.google/docs/cli/reference/) | Supported native, user-owned layouts on macOS and Linux. Check the known installer path, release evidence and executable. Mac additionally requires the expected developer identity and a valid signature. Linux executable checks establish the layout and owner, without a Mac signing identity. An identified but unversioned launcher can be reviewed locally. |
| [Homebrew](https://docs.brew.sh/Manpage) | Selected Codex and Claude Code CLI casks and supported Gemini CLI, Ollama and llama.cpp formula installations. An active link, matching release and known source receipt are required. A separately updated GUI app does not inherit an old package receipt. |
| [Windows Package Manager](update-windows-tools.md) | Matching current-user portable installations of Claude Code, Codex CLI, Grok CLI, Antigravity CLI and Copilot CLI. The exact source and installer type are rechecked. No system-wide upgrade or forced closing. |
| Other channels | Publisher handoff. npm packages may require install scripts or optional platform binaries. Metadata alone cannot guarantee a working replacement. OS and driver updates require the operating system’s own controls. |

A CLI user can review one supported channel without starting it. Use the ID returned by that review to approve it on the same installation. A local review expires in 120 seconds. A remote one can expire sooner when evidence becomes stale.

```sh
agentmeter update --tool claude --inspect
agentmeter update --start claude
agentmeter update --start claude --review REVIEW_ID --apply
agentmeter update --machine studio --all --inspect
agentmeter update --machine studio --start codex
agentmeter update --machine studio --start codex --review REVIEW_ID --apply
```

The [local ledger](../src/Engine/ToolUpdateReview.swift) consumes each approval once, binds the method and current installed release, records outcomes and limits recent history. The updater rechecks the installation before dispatch. Local and remote requests share the same per-tool retry time on the target. Older reporters can omit this time. The target still checks the request. [Managed actions](fleet-management.md) require a direct, current 0.9.3 or newer reporter, administrator role and separate `insights` and `tool-updates` grants. Existing monitoring grants do not acquire this permission. Only the reporting installation selects its fixed updater. Requests cannot supply a shell command, installer URL, file path or credentials. Review [the managed test cases](../Tests/Portable/FleetToolUpgradeTests.swift) for expiry, grant changes, interruption and replay.

## Set aside a release

For a specific available version, set it aside for 24 hours. This only affects the update list in this viewer, for the selected installation and version. A newer version appears normally. The setting does not schedule a notification.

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
