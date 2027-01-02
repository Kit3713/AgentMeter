# AgentMeter on the Mac desktop

**Availability.** The [0.9.7 Mac ZIP and installer](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.7) include the signed **Pinned readings** extension. Apple accepted both the app and installer for notarization. Their expanded app files matched. Sharing starts off. The menu bar, Dock and desktop panel work without sharing. See [checks and remaining limits](verification-0.9.7.md).

## Choose a reading

1. Launch the installed AgentMeter app once so macOS can discover the widget. In **Settings → Menu bar & widgets → Pinned view**, choose this Mac, an existing Fleet computer or the Fleet summary. The pin is separate from the computer open in the dashboard. [Apple’s gallery requirements](https://developer.apple.com/documentation/widgetkit/creating-a-widget-extension)
2. Turn on **Share pinned readings with Apple widgets**. Sharing starts off. If you see a message about a widget-enabled build instead of the switch, this copy cannot publish a widget.
3. Keep AgentMeter running. On macOS 14 or later, Control-click the desktop, choose **Edit Widgets** and search for AgentMeter. Add **Pinned readings** in a small, medium or large size. The gallery preview uses example data. [Apple’s widget instructions](https://support.apple.com/guide/mac-help/desktop-menu-bar-and-dock-mchlws12345m2/mac)

The quota preset starts with the tightest window. Each bar shows the remaining share of its own five-hour or seven-day allowance. The gradient spans only the filled length. A zero balance leaves an empty track. The shared Antigravity and Claude mark represents one allowance.

When available, the reading includes the [plan forecast](plan-forecasts.md) for each window. **Early** means the estimate has limited evidence. **Budget** shows the percentage points per hour available until reset. Forecasts describe the saved observation. The widget never extrapolates while the Mac app is closed.

## Style one widget

Control-click the widget, choose its **Edit** command, make your selections and click **Done**. Each copy has its own appearance. All copies follow the computer and view pinned in AgentMeter. [Apple’s customization guide](https://support.apple.com/guide/mac-help/mchl52be5da5/mac)

- **Percentages** follows the app’s **Menu bar percentage** setting by default. Choose **Show** or **Hide** to override it.
- **Quota colors** follows AgentMeter or uses the selected palette. Choose **High contrast** for a solid, high-contrast fill.
- **Background** offers System, Light, Dark, Ocean, Mint, Plum and Peach. System tint and background removal take precedence. Increasing contrast in macOS simplifies colored backgrounds and strengthens the fill. [Widget rendering modes](https://developer.apple.com/documentation/widgetkit/preparing-widgets-for-additional-contexts-and-appearances)

VoiceOver labels include the allowance window, percentage remaining, low-balance warning and reset time. Hiding the visual percentage preserves the spoken equivalent of the bar.

## Control Center and Live Activities

On macOS 26 or later, choose **Control Center → Edit Controls → Pause AgentMeter widgets**. Pausing removes the shared reading and asks macOS to refresh. Resuming waits for another authorized reading, so an old value cannot reappear from the shared file. This control cannot enable app sharing, change Fleet grants, contact a reporter or act on a timer. [Apple’s Control Center guide](https://support.apple.com/guide/mac-help/mchl50f94f8f/mac)

On macOS 27.3 or later, a build with ActivityKit support also offers **Start 15-minute Live Activity** in the same settings. A fresh pin and system permission are required. **Stop Live Activity** ends it early. Switching the pin, losing access or pausing the widget ends the session. A stale deadline caps every update even if the app quits unexpectedly. No push token or remote start is used. [Apple’s Live Activity lifecycle](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)

## Freshness and privacy

The widget reads a small local snapshot from the Mac app. It has no Fleet connection, network entitlement, provider login or CLI subprocess. The host reads the same saved summaries as `agentmeter glance --json`, including for an already-authorized headless reporter. An offline or revoked machine cannot supply new live values. **Partial** means some evidence is missing. **Verified waits** counts only the machines that could report them.

The snapshot contains the safe computer nickname or Fleet scope, preset, observation and expiration times, display preferences, up to eight formatted metrics and up to four quota windows. A Fleet quota can identify its reporting nickname. Prompts, session titles, personal paths, model or account names, installation IDs, private notices and credentials are excluded. Do not enable sharing on a visible desktop if those summaries would expose sensitive work.

The deadline is the earliest applicable source expiry, forecast cutoff, reset or timer deadline, capped at five minutes after publication. A legacy result without an expiry gets at most 15 seconds and must be under a minute old. An expired timeline entry contains no readings. The host coalesces ordinary writes, requests a reload when the selection or coverage changes and removes the current snapshot when sharing stops. WidgetKit controls actual redraws and can keep an older image visible until it grants a refresh. Use the dashboard for time-critical decisions. [WidgetKit’s refresh budget](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)

## Build and verification

Run the offline check from the repository root on a Mac with full Xcode selected. The optional second command also writes synthetic SwiftUI previews to a new directory.

```sh
bash Integrations/Apple/check.sh
bash Integrations/Apple/check.sh --previews work/widget-previews
```

The check uses two Xcode build jobs and a temporary source copy. It compiles the actual WidgetKit extension with code signing disabled, checks its bundle identity and deployment target, validates the widget configuration and Control Center metadata and checks that ActivityKit is weak-linked when available. It also exercises the older-SDK source paths, malformed and expired input, loss of access, pause and resume, transfer labels, quota artwork, appearance settings, spoken labels and the unentitled host. The expected full-feature build uses Xcode 27.3 with the macOS 27.3 SDK. The app and extension keep their macOS 14.0 deployment floor.

The check builds and expands two temporary, unsigned installers with synthetic app and CLI files. One includes the unsigned extension. It verifies each payload and its executable permissions using the release script’s own checks, including deliberate permission failures. Neither package is installed. A separate simulation exercises staging with and without a private review profile while blocking external processes.

### Optional Developer ID release

The default build omits the extension. The [packaging script](../Packaging/release.sh) accepts the widget option only in the [Developer ID release workflow](../Packaging/notarize.sh). The following command **signs and submits the app and installer to Apple for notarization**. Use it only for an authorized release from the repository root, with the same team’s Developer ID Application and Installer identities and the existing notary profile available. No credentials or signing profile go in the source tree.

```sh
AGENTMETER_APPLE_WIDGETS=1 bash Packaging/notarize.sh --release
```

The [staging helper](../Integrations/Apple/stage.py) derives the signing team and gives the host and extension the Mac-only App Group `<TeamID>.io.github.kit3713.AgentMeter.widgets`. Apple permits this identifier format without group registration or a provisioning profile. The extension’s only other entitlement enables App Sandbox, which macOS also permits without a profile. This group cannot share Keychain items. The [optional private-review profile](../CONTRIBUTING.md) stays independent, and the CLI receives neither permission. [App Groups on macOS](https://developer.apple.com/documentation/xcode/accessing-app-group-containers) · [Apple’s provisioning rules](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)

The helper checks the extension identity and versions, enables Live Activities on compatible builds, signs the nested extension and signs the containing app last. It verifies both identities and permissions before packaging. [Apple’s signing guidance](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)

### Verify a distributed build

Test each intended artifact on a clean test Mac. After installation, verify the resulting app, using the actual install location if it differs. [Apple’s post-install check](https://developer.apple.com/forums/thread/774247)

```sh
app=/Applications/AgentMeter.app
widget="$app/Contents/PlugIns/AgentMeterWidgets.appex"
codesign --verify --strict "$widget"
codesign --verify --deep --strict "$app"
syspolicy_check distribution "$app"
```

1. On macOS 14 or later, launch the installed copy and check gallery discovery. Sharing should start off. Enable it and verify all three sizes against a synthetic reading. Edit two copies independently, then check system tint, increased contrast and VoiceOver.
2. Switch between local, managed and Fleet targets. Compare each with the same saved Glance result. Verify that expiry, lost authorization and disabling sharing remove old figures. Quit and relaunch.
3. On macOS 26 or later, pause in Control Center. Resume and check that a new reading arrives. On macOS 27.3 or later with ActivityKit, verify permission denial, manual stop, pin changes and the 15-minute limit.
4. Record the artifact, OS, observed result and any unverified combinations. Repeat with persistent private review if that option ships.
