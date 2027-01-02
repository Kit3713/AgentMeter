# Private alerts in Fleet Connect

**AgentMeter 0.9.7** · [What can trigger a warning](security-0.9.7.md) · [Coverage by platform](security-coverage.md) · [Verification](#verification)

Open **Security & Privacy** on the computer you want to watch. You can receive a warning while the dashboard is closed if AgentMeter is still running. Opening private details always requires a person at the viewing desktop.

| What you want | Where to start |
| --- | --- |
| Warn me about this computer | [Turn on local monitoring](#this-computer) |
| Show warnings from a Linux server on my Mac | [Use the existing headless collector](#a-cli-only-reporter) |
| Show warnings from a Windows PC on my Mac | [Share from the Windows desktop](#windows-to-mac) |
| Read which areas changed on a remote machine | [Approve a private recipient](#protected-remote-review) |
| Check briefly, or use an older reporter | [Temporary watch](#temporary-local-watch) · [Earlier versions](#earlier-versions) |

An alert asks you to compare related observations with work you authorized. A normal installer can cause several changes. AgentMeter does not block programs, identify a file’s reader or writer, prove an upload or guarantee that it will detect unwanted activity. A quiet watch gives no assurance that a machine is safe.

## This computer

1. Choose this computer in the sidebar and open **Security & Privacy**. On a Mac, look for **Background alerts**. On Windows or Linux, find **Private alerts**.
2. For [optional checks](#optional-checks), open **Alert settings** with the sliders on Mac or **Options** on Windows or Linux. Choose these before starting. The default watch follows selected configuration, startup, hosts, network, trust and Fleet policy changes.
3. Turn on the **Background alerts** switch on Mac or **Monitor in background** on Windows or Linux. Allow system notifications if prompted. Look for a recent **Checked** time. **Partial coverage** means some selected evidence was unavailable or interrupted.
4. For details choose **Review alerts** or **Review warning** on Mac, or **Review…** on Windows or Linux. Complete the [local identity check](#desktop-verification). You can review even without a banner. Choose **Hide details** when done.

Monitoring continues when you switch pages. AgentMeter remembers the choice at the next app launch. It cannot observe activity while closed or recover events from before a watch started. **Compare snapshots** on Mac and **Watch changes** on Windows and Linux compare readings every 30 seconds while that page is open. These are separate from background alerts.

## Before connecting two computers

The **reporter** is the machine being watched. The **controller** is the desktop receiving warnings. Both need 0.9.7 or later for automatic remote warnings. A warning alone carries no private report.

1. Use a [direct Fleet connection](../FLEET.md) and a [restricted management enrollment](fleet-management.md#connect-an-authorized-controller) to the same installation. Choose the **administrator** Fleet role on both sides. Run AgentMeter as the ordinary user who owns the readings. The Fleet administrator role requires no elevated OS session. A linked hub, shared folder or cached report cannot deliver a private check.
2. On the controller, run `agentmeter manage identity --json`. Its `machineID` is `CONTROLLER_ID`. On the reporter, run `agentmeter manage identity --json` for `REPORTER_ID` and `agentmeter manage grants --json` to find the matching `controller`. Compare the IDs privately. Use the full IDs without spaces in commands.
3. The reporter needs a current administrator grant for that controller with **both** `insights` and `ai-privacy`. Keep a suitable existing grant. If you need a new one, this example previews one day of access on the reporter.

~~~sh
agentmeter manage grant CONTROLLER_ID --role administrator --allow insights,ai-privacy --hours 24
~~~

Review the full scope before repeating with `--expected REVISION --apply` using the revision from this preview. A grant replaces the controller’s previous permissions. Include every permission you intend to keep. Changing the grant invalidates existing warning sharing and private approval, even if the named permissions stay the same. These scopes also allow ordinary Insights and AI privacy inspections.

## A CLI-only reporter

For a Linux server that only needs to notify your Mac, enable **warnings only**. The server needs no desktop, private review key or graphical authentication package.

1. Complete the [connection checks](#before-connecting-two-computers). On the server, use the existing collector’s account. Replace `CONTROLLER_ID` with the Mac’s installation ID, never its nickname.
2. Add `--notify-controller CONTROLLER_ID` to the **single** history collector. If it runs under a service manager, edit that service’s existing arguments and restart it once. For example, the standard Linux user service is `agentmeter-fleet.service`. For a foreground collector the complete command is below.

~~~sh
agentmeter fleet watch --history --notify-controller CONTROLLER_ID
~~~

3. Keep that collector running. [Enable checks on the Mac](#receive-warnings-on-the-controller). Look for **Warnings only** and a recent check time.

This mode requires `--history`. Do not combine it with `--once` or `--private-alerts`. A successful history update alone cannot confirm that warnings are enabled. If the warning watch cannot start, history may continue with a warning on standard error. Correct the approval or launch options, then restart that collector. To review categories remotely, [set up protected review](#protected-remote-review) and replace the warning-only launch option. Restarting loses earlier observations.

## Windows to Mac

For example, to follow a Windows computer named `MSI` from a Mac, complete the [connection checks](#before-connecting-two-computers) with the Mac as controller.

1. On **MSI**, open **Security & Privacy → Private alerts** for **This computer**. Enable **Monitor in background** and wait for **On · Checked**.
2. Open **Options → Send generic warnings to…**. Choose the Mac under **Choose administrator…**, check the expiry and select **Share warnings**. Confirm the sharing deadline appears. If the list is empty, check the Mac’s grant on MSI.
3. On the Mac, [enable checks](#receive-warnings-on-the-controller) for `MSI`. To see the affected areas, review locally on Windows. Sharing from the desktop offers warnings only.

Sharing can expose an already pending warning. The Windows app must stay running. Sharing ends on app exit, monitor stop or grant loss. Re-enable sharing after relaunch, even if local monitoring resumed. A Linux desktop uses the same controls. A Mac acting as reporter uses **Alert settings → Share warnings…**, then the chosen controller and **Share with …**. Only one controller can receive the warning feed from a reporting profile at a time.

## Receive warnings on the controller

- **Mac** — Select the reporter in the sidebar and open **Security & Privacy**. Turn on **Background alerts** for that computer. **Fleet → Machines** also has a shield beside each computer. **Alert settings → Check connection** requests another check. System Settings → Notifications controls banners. **Play a sound** and **Include computer names in notifications** apply to all security warnings on this Mac. Names are off by default.
- **Windows or Linux** — Choose **Fleet → Machines → Security** beside the reporter, then **Private alerts → Check in background**. Look for a tray warning or the pending notice in the dashboard. **Options** includes an extra system sound setting.

The desktop checks selected reporters about every 30 seconds while running. It reads a generic signal without asking you to authenticate. **Warnings only** on Mac or **Notifications only** on Windows and Linux means this signal offers no remote details. **Dismiss** clears the displayed reminder on this desktop. It cannot acknowledge activity on the reporter. An earlier warning may outlive its evidence.

If monitoring is interrupted, check the reporter’s version, direct route, installation ID, clocks, current grant, launch options and app or collector. Refresh the Fleet connection if its report is stale. A failed request is different from a successful quiet check. Your operating system can also suppress banners.

## Protected remote review

Use this path to read the affected categories on an authorized desktop, including for a headless reporter. You can keep warnings optional. The reporter needs a separate expiring approval and one CLI collector running in private review mode. Stop any desktop warning share first.

![Synthetic pairing screen with two installation IDs, a grouped public fingerprint, Copy preview command and Check reporter](images/private-pairing.png)

*The illustration uses a disposable test profile. Keep real pairing screens and commands private.*

1. Complete the [connection checks](#before-connecting-two-computers). On the controller select the reporter and open **Security & Privacy**.
2. **Mac** — Open **Alert settings → Manage access…**, expand **Manage access** in the sheet and choose **Use session recipient** or **Use Keychain recipient** if offered. **Windows or Linux** — Open **Private alerts → Set up… → Set up operator key…**. Complete the system prompt.
3. For automatic warnings, leave **Include approval for background warnings** on Mac or **Include generic notifications in the approval preview** on Windows or Linux selected. For manual review only, clear it. Choose **Copy preview command**. It copies both IDs and the public key. It grants no access and starts no watch.
4. Review and run the preview on the reporter. The one-hour example below includes warnings. Replace all uppercase placeholders with the actual values. The reporter checks `--expected-id` against its own installation.

~~~sh
agentmeter manage approve-alerts CONTROLLER_ID --expected-id REPORTER_ID --recipient PUBLIC_KEY --hours 1 --notifications
~~~

5. Compare both IDs and every group of the public fingerprint against the trusted desktop. Check the scope, expiry and any replacement warning. The reporter cannot independently verify who controls the supplied key. Within five minutes, repeat the same proposal with its returned revision and the full uninterrupted fingerprint. Only one private recipient can be approved.

~~~sh
agentmeter manage approve-alerts CONTROLLER_ID --expected-id REPORTER_ID --recipient PUBLIC_KEY --hours 1 --notifications --pin FINGERPRINT --expected REVISION --apply
~~~

6. For manual review only, omit `--notifications` from **both** commands. Never add it to `fleet watch`. If any selection changes, preview again. Start or restart the single collector on the reporter with the verified fingerprint. Remove any `--notify-controller` option first.

~~~sh
agentmeter fleet watch --history --private-alerts FINGERPRINT
~~~

7. For automatic warnings, also [enable checks on the controller](#receive-warnings-on-the-controller). Open **Review alerts** or **Review warning** on Mac, or **Review…** on Windows or Linux. Stay on the same machine through verification. For a manual two-step check, use **Check private alerts** on Mac or **Check reporter** on Windows or Linux inside setup, then **Verify and review**. A sealed report can be ready even when nothing changed. **Discard report** closes it unopened.

## Temporary local watch

Leave local background monitoring off. On Mac use **Alert settings → Start a temporary watch… → Start private watch**. On Windows or Linux choose **Private alerts → Temporary watch… → Start 30-minute watch**. Choose any optional sources before starting. Keep the workspace open and choose **Verify and review** to read notices. Stop explicitly with **Stop and clear** on Mac or **Stop watch** on Windows or Linux. This watch lasts at most 30 minutes and retains the latest notice per area for up to 15 minutes.

## Earlier versions

An authorized 0.9.5 or 0.9.6 reporter can still answer manual encrypted checks. On older viewers, open the selected computer’s **Security & Privacy → Private alerts** and set up the recipient there. A 0.9.7 viewer omits the new warning option for an older reporter. The same commands also work for manual review only on 0.9.7.

Use the [protected review instructions](#protected-remote-review) to compare and approve the preview before starting the one collector. Omit `--notifications` from both approval commands.

~~~sh
agentmeter manage approve-alerts CONTROLLER_ID --expected-id REPORTER_ID --recipient PUBLIC_KEY --hours 1
agentmeter manage approve-alerts CONTROLLER_ID --expected-id REPORTER_ID --recipient PUBLIC_KEY --hours 1 --pin FINGERPRINT --expected REVISION --apply
agentmeter fleet watch --history --private-alerts FINGERPRINT
~~~

Use **Check private alerts** or **Check reporter** and verify to open. Older readers and reporters use the shorter 15-minute report without grouped warning history.

Upgrading does not add warning permission to an existing private approval. For warnings with protected review, obtain a new preview and approval with `--notifications` and restart the one collector. On 0.9.7, `agentmeter manage grants --json` shows `privateReview.notifications` when a private approval exists. That setting describes the approval, not whether the collector is running. Warning-only sharing uses the ordinary grant and has no requirement for a `privateReview` entry.

## Follow new notices without leaving details open

For an optional five-minute follow-up, open the reporter’s setup panel. Select **Check for new notices for up to 5 minutes** on Mac or **Check for new notices for 5 minutes** on Windows or Linux before requesting a private report. Verify to open it. While the panel remains active, it checks about every 30 seconds for new notices, including individual changes that may not trigger a background warning.

The five minutes start at the initial request. The first positive, a new check, cancellation, loss of focus, changed connection or permission expiry can end follow-up sooner. Choose **Stop checks** to end it. Verify again to see any details. The initial follow-up report covers up to 15 minutes. For longer history use regular review without follow-up.

## Optional checks

Both options default off. Choose them on the computer being watched. A desktop controller cannot expand a reporter’s scope. A warning-only CLI collector accepts the options on its launch command. With protected remote review include the same options on the approval preview, the approval with `--apply` and the collector launch.

| Option | What to expect |
| --- | --- |
| `--sensitive-access` on Linux | Access notifications for selected existing, user-owned SSH, cloud, home environment and browser files. An absent file, replacement or unsupported filesystem can leave gaps. |
| `--sensitive-access` on Windows | Future matching Windows 4663 version 1 records for fixed locations. This requires existing auditing and permission to read the events. AgentMeter leaves audit policy unchanged. |
| `--ai-connections` on all three systems | Checks eligible AI-linked processes about every 30 seconds for a listener beyond loopback or a non-loopback TCP connection by a child. The CLI collector needs `--history`. Brief activity can be missed. |

On Windows and Linux the desktop choices are **Include sensitive file access** and **Include AI connection checks**. The temporary watch labels the first **Include file access notices**. A Mac can review supported remote file-access notices but cannot collect them locally. A file notice and TCP sample observed together do not establish a link between them.

For example, to request both sources on Linux with protected review and automatic warnings, preview this exact combination. Wait for the matching revision and independently compare the fingerprint before running the second line. Use the third line only for the single collector.

~~~sh
agentmeter manage approve-alerts CONTROLLER_ID --expected-id REPORTER_ID --recipient PUBLIC_KEY --hours 1 --notifications --sensitive-access --ai-connections
agentmeter manage approve-alerts CONTROLLER_ID --expected-id REPORTER_ID --recipient PUBLIC_KEY --hours 1 --notifications --sensitive-access --ai-connections --pin FINGERPRINT --expected REVISION --apply
agentmeter fleet watch --history --private-alerts FINGERPRINT --sensitive-access --ai-connections
~~~

## Stop or change access

- **Receiving desktop** — Turn off **Background alerts** or **Check in background** for that reporter. Use **Alert settings → Manage reporters** on Mac, or **Options → Manage reporters** on Windows and Linux, to stop checks for a renamed or unavailable reporter. This stops the viewer’s automatic checks and leaves the reporting computer unchanged.
- **Reporting desktop** — Choose **Stop sharing warnings** on Windows or Linux or **Stop sharing** on Mac to end only the feed. To stop local monitoring and clear recent observations, turn off the local switch. Confirm **Stop and clear** on Mac.
- **CLI collector** — Remove `--notify-controller CONTROLLER_ID` or `--private-alerts FINGERPRINT` and the optional private flags from its launch arguments. Restart the same collector. Keep `--history` if you want ordinary history.
- **Private approval** — On the reporter preview withdrawal, then use that preview’s revision. This ends protected review and any warnings tied to that approval. It leaves other Fleet permissions in place. For warning-only mode, stop its feed separately.

~~~sh
agentmeter manage withdraw-alerts CONTROLLER_ID
agentmeter manage withdraw-alerts CONTROLLER_ID --expected REVISION --apply
~~~

## Desktop verification

| Viewer | Requirement |
| --- | --- |
| Native Mac app | Verify in the system prompt. A session recipient lasts until AgentMeter quits. A persistent Keychain recipient requires a separately provisioned app with the necessary access group. |
| Windows | Windows Hello from the unlocked local console on Windows 11 or later. Remote review also needs a protected operator key. |
| Linux | A local, unlocked graphical session, `loginctl`, `pkcheck`, a desktop authentication agent and the reviewed polkit policy. OpenSSL 3 supports the in-memory recipient. |

If the Mac prompt disappears, use a viewer running 0.9.6 or later. Stay in AgentMeter and return to the original window after verification. Quitting a viewer with a session key requires a new pairing and collector restart. On Linux, keep the setup window open or a reporter subscription active to retain the in-memory key.

On a Linux **viewing desktop** the AppImage includes the policy under `usr/share/polkit-1/actions`. It does not install it. A local administrator can review [the policy](../Packaging/Linux/io.github.kit3713.AgentMeter.review.policy) and install it from a checked-out release. A Linux server reporting to a Mac needs none of these desktop components.

~~~sh
sudo install -o root -g root -m 0644 Packaging/Linux/io.github.kit3713.AgentMeter.review.policy /usr/share/polkit-1/actions/io.github.kit3713.AgentMeter.review.policy
~~~

## What is measured

The running background collector keeps the latest observation time per area and up to five grouped warnings for **up to 24 hours in memory**. Stopping or restarting it clears those observations. There is no durable event history or backfill. Times describe when the reporter observed activity, displayed in the viewer’s local time zone.

A protected approval lasts 1–24 hours from preview and can end earlier with the underlying grant. A warning-only share follows the grant and the reporting process. An ordinary Fleet grant defaults to 24 hours and can last 1–720 hours. A sealed report is usable once for at most 90 seconds, subject to earlier freshness and permission deadlines. Revealed details hide within 45 seconds or on loss of focus. [Timing and coverage](security-0.9.7.md) explains how these limits interact.

## Data and access boundaries

A generic check returns the check time, expiry, coverage status, review availability and an opaque identifier if a warning is pending. It shares no categories, counts, addresses, paths or contents. An encrypted review can reveal categories, times, coverage and sampled process counts. Ordinary CLI output, MCP, mobile feeds, widgets and normal Fleet reports do not include these private observations.

Desktop choices, grants, public recipient information and audit records can persist. Temporary exchange files and system notifications can leave traces. Keep setup screens and reports private. See [what leaves the reporter](security-0.9.7.md#what-leaves-the-reporter) for details.

## Verification

See [test coverage and remaining checks](security-0.9.7.md#verification) and the [manual review checklist](https://github.com/Kit3713/AgentMeter/wiki/Private-review-checklist). Synthetic tests cannot establish that banners or identity prompts work on a particular desktop.
