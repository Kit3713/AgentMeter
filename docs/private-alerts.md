# Private alerts in Fleet Connect

**AgentMeter 0.9.6** · [What the monitors see](security-coverage.md) · [Security project](https://github.com/users/Kit3713/projects/1) · [Testing](#verification)

Use **Security & Privacy → Private alerts** on the desktop to investigate recent activity. Select **This computer** to watch locally. To review a server without a desktop, select that computer in Fleet Connect and open the same page. The reporter needs one CLI collector and a separate approval for the viewing desktop. From **Fleet → Machines**, use the shield or **Security** shortcut beside a computer to open its page directly. The overview shows no private event details. No browser login, public port or second collector is needed.

![A test reporter in the Qt client with two installation IDs, a fingerprint displayed in eight groups, Copy preview command and Check reporter](images/private-pairing.png)

*Disposable test profile. The IDs and fingerprint in this image are synthetic. Compare the values on your own desktop and reporter. Keep real pairing screens out of public reports.*

## Before you start

- The regular **Watch changes** control compares privacy snapshots every 30 seconds. The separate **Private alerts** control uses operating system notifications. A quiet watch cannot clear a machine.
- The user starts the watch. Nothing blocks a tool or sends telemetry. There is no catch-up from before the watch started. A reminder to verify locally gives no event details. Times in a private review use the viewing computer’s time zone and show seconds. They describe when the reporter observed a notice. A sealed report is available on a connected, authorized reporter even when nothing changed.
- An area can change during a routine install, account change, package update or manual edit. A file replacement, rename or metadata change can also produce a notice. A change alone cannot identify an AI, prove the content changed, or show a file read or an upload.
- The desktop and CLI monitor the current user's supported locations. A server's desktop environment is irrelevant. Run the single collector as the intended user. A root or elevated watcher is refused. The watcher does not install a service, apply operating system audit policy or request additional privileges.

## This computer

Choose **Start private watch**. The session lasts up to 30 minutes. Keep the review workspace open. To see which areas changed, request review and complete the operating system's interactive check. Details disappear after at most 45 seconds and on leaving the foreground. Stop the watch or leave the workspace to discard local notices. The screen may still be observable by a person or process that can see the desktop.

## A CLI-only reporter

**The CLI sets up the watch. The human reads events in Fleet Connect.** An SSH shell, existing AI privacy grant, ordinary Fleet report or successful collector status alone cannot open a report.

1. Check that both computers are running a build with this feature. Use an existing [direct, restricted Fleet enrollment](../FLEET-DIAGNOSTICS.md). Confirm the reporter installation ID. Shared folders, linked hubs and cached summaries have no review route.
2. On the viewing desktop, select the reporter and open **Security & Privacy → Private alerts**. Set up a recipient and verify your identity. Choose **Copy preview command**. The clipboard will contain both installation IDs and the public key. Keep this setup information out of public posts. The command contains no private key, fingerprint confirmation or approval.
3. On the reporter, inspect `agentmeter manage grants`. Find the viewing installation's **controller ID**. The grant must have the administrator role with at least `insights,ai-privacy`. Grant only the necessary scopes. Replacing an ordinary grant changes its revision and ends an existing private approval.
4. Review the command and run it on the reporter. It rejects a different installation ID. The preview does not start a watch. To prepare the command manually, replace all three capitalized placeholders.

```sh
agentmeter manage approve-alerts CONTROLLER --expected-id REPORTER --recipient PUBLIC_KEY --hours 1
```

5. Compare the controller ID, reporter ID and every fingerprint group. The desktop groups digits for readability. Use the original uninterrupted fingerprint from the matching CLI preview for command input. Check the expiry, optional sources and any replacement warning. Only approve a key that you observed in the trusted desktop app. The reporter cannot independently verify how a recipient protects its private key. Apply the same proposal within five minutes using its displayed revision and the independently checked fingerprint. Any change to the key, controller, duration, scopes or underlying authorization requires a new preview. The expiry is measured from the preview. There can be one active recipient. Approval lasts 1 to 24 hours and ends at the earlier parent grant expiry.

```sh
agentmeter manage approve-alerts CONTROLLER --expected-id REPORTER --recipient PUBLIC_KEY --hours 1 --pin FINGERPRINT --expected REVISION --apply
```

6. Start the reporter’s **single** watch with that fingerprint. If it already runs as a service, edit its existing launch arguments and restart that service once. Preserve its other arguments. Do not start another watch. Here is an example for a history collector.

```sh
agentmeter fleet watch --history --private-alerts FINGERPRINT
```

7. On the viewing desktop choose **Check private alerts** or **Check reporter**. Verify to open the result. The reporter must still be connected and authorized when verification finishes. Use **Discard report** to dismiss a sealed result without opening it. Use **Hide details** while reading, even at the bottom of a long report. Check again to view a new report. There is no remote acknowledgement, background decryption or unattended alert export.

To withdraw just the private approval, preview this on the reporter, then repeat with the returned revision. The normal collector and its existing Fleet permissions can continue. Remove the extra launch option before the next ordinary restart. For a new approval, verify its fingerprint and restart the single watcher.

```sh
agentmeter manage withdraw-alerts CONTROLLER
agentmeter manage withdraw-alerts CONTROLLER --expected REVISION --apply
```

## Follow new notices without leaving details open

Choose the optional five-minute follow-up on the viewing desktop before checking a server. Verify once to open the starting report. While this panel remains active, Fleet Connect checks for new notices about every 30 seconds. A generic prompt means there is something new to review. Check the server again and verify your identity to see the details.

Follow-up stops on the first positive, cancellation, a new check, dismissal, loss of focus, an unavailable or changed connection, permission loss or expiry. The five minutes start at the first report request. A slow identity check uses part of that time. Details still hide after at most 45 seconds. The watch compares file notices by area. A second area observed in a later poll can be detected even if the first area’s timestamp falls in the same second. Repeated signals within a single area and second can merge. A listener that stays visible across successive samples does not produce a notice every 30 seconds. A new positive after a quiet or unavailable check can prompt another review.

## Optional checks

Both options start off. On a desktop, select the options before starting the local watch. On a server, include the same options on the approval preview, the approval with `--apply` and the launch of `fleet watch`. The preview lists the chosen options. A controller cannot expand them. The approval and launch must agree exactly. If private review fails to start alongside `--history`, the ordinary history collector continues with a generic warning. A new approval requires a new launch.

| Option | Evidence available | Limits |
| --- | --- | --- |
| `--sensitive-access` on Linux | Access notifications from inotify for selected existing, user-owned SSH, cloud, home environment and browser files. Only fixed inode marks are requested. | Any application can cause a notification. Nothing identifies the reader or bytes read. No recursive discovery. Absent alternatives, renames, memory-mapped work and unsupported filesystems can leave gaps. |
| `--sensitive-access` on Windows | Requests only future, matching Windows 4663 version 1 File audit records for six fixed locations. It checks whether the OS reported use of the ReadData or ListDirectory right. | Requires existing auditing and permission to subscribe. AgentMeter changes neither. Even a successful subscription remains partial. [A separate Windows test channel](https://github.com/Kit3713/AgentMeter/actions/runs/53089890822/job/164398755781) delivered all six expected records and excluded 18 controls. Real Security audit delivery is unverified. |
| `--ai-connections` on all three platforms | Every 30 seconds, starting with the first check, use a recent local AI process sample and recheck process identity with the OS. Flag a non-loopback or wildcard listener, or an established non-loopback connection by an AI-linked child. | Requires `--history` on the headless collector. At most 128 eligible process lifetimes from a sample up to 90 seconds old. The private report includes the process sample source, age and number of verified processes when available. Short activity can be missed. A TCP connection has no direction, contents, public reachability or data-transfer proof here. |

An example for a Linux reporter follows. Use the exact verified fingerprint and revision from the preview.

```sh
agentmeter manage approve-alerts CONTROLLER --recipient PUBLIC_KEY --sensitive-access --ai-connections
agentmeter manage approve-alerts CONTROLLER --recipient PUBLIC_KEY --sensitive-access --ai-connections --pin FINGERPRINT --expected REVISION --apply
agentmeter fleet watch --history --private-alerts FINGERPRINT --sensitive-access --ai-connections
```

A Mac can review either type of approved remote evidence. A Mac reporter cannot collect these file-access notices. The current implementation does not use Endpoint Security. A file notice and TCP observation shown together cannot establish a connection between the two events.

## Desktop verification

**If the Mac prompt disappears immediately**, update the viewer to 0.9.6 or later. An enrolled 0.9.5 reporter can still answer. Open the shield beside that computer in **Fleet → Machines** and choose **Private alerts → Use session recipient**. Finish the macOS prompt and stay in AgentMeter until the public fingerprint appears. A different app, a closed sheet, a sleeping Mac or an expired report can interrupt the check. Return to the selected computer, refresh its connection and try again.

The Mac never treats a return to the foreground as verification. A successful system check must be followed by a return to the original key window. The viewer waits up to two seconds for AppKit to restore it and does not activate itself. Opening a report requires its own check. For a session recipient, quitting AgentMeter means you need to pair a new key and restart each approved collector.

| Viewer | Human check | How to prepare |
| --- | --- | --- |
| macOS native app | LocalAuthentication | Use the explicit session recipient, or a user-presence Keychain recipient when the signed app has the necessary provisioned access group. Session keys disappear on app restart. |
| Windows Qt | Windows Hello in a local interactive session on Windows 11 or later | The protected Windows software key must be available for Fleet review. A fresh Windows verification is required even if the key provider caches access. |
| Linux Qt | Active local, unlocked graphical session with a fresh polkit administrator challenge | Requires loginctl, pkcheck, a desktop authentication agent and the reviewed policy below. OpenSSL 3 supports the in-memory Fleet recipient. A restart needs a new recipient. |

**Mac builds.** The normal local build uses session-only enrollment. A [separately provisioned Developer ID package](../CONTRIBUTING.md#maintainer-release-checks) can enable the app’s private Keychain group. The CLI never receives that entitlement. This is separate from Apple’s approval for a future Endpoint Security extension. See [Apple’s Keychain access group guide](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps).

On Linux a local administrator can review [the policy](../Packaging/Linux/io.github.kit3713.AgentMeter.review.policy) and install it from a checked-out release that includes the feature. The AppImage also ships a copy under `usr/share/polkit-1/actions`. It does not install policy on your system. **This applies to the viewing desktop only.** A headless Linux reporter needs no desktop authentication packages.

```sh
sudo install -o root -g root -m 0644 Packaging/Linux/io.github.kit3713.AgentMeter.review.policy /usr/share/polkit-1/actions/io.github.kit3713.AgentMeter.review.policy
```

The policy permits a fresh administrator challenge only in an active session. A missing, unexpected or noninteractive configuration leaves the view locked. The app cannot guarantee isolation against a compromised OS, administrator, modified viewer or code with access to its memory. Session keys are software keys. Treat screen capture, remote desktop software, process dumps and same-account code as risks.

## What is measured

The shared Swift engine polls a bounded set of native notification sources roughly once per second. It keeps the most recent **observation time** per area for at most 15 minutes and flags known gaps for the watch. Repeated events can merge. The displayed number of areas counts distinct categories that have at least one retained notice. It cannot measure how many writes occurred. A missing target, dropped notification, network filesystem, unobserved redirection or short-lived change can yield incomplete coverage.

The eleven base areas cover Codex, Claude Code and Claude user configuration, Gemini CLI, Grok, Ollama, the Fleet policy, the system hosts file, user startup items, network settings and local trust settings. The additional file-access and TCP checks add four and two categories respectively, for up to 17. Areas counted as covered have at least one current source. One armed location can cover only part of an area. Exact sources, test controls and caveats are in the [Linux](../Observers/Linux/README.md), [Windows](../Observers/Windows/README.md) and [macOS](../Observers/macOS/README.md) adapter notes. File-change notices can reflect any writer at a watched location. It does not label a vendor as malicious.

## Data and access boundaries

- An approved viewer supplies a public RSA-3072 modulus with exponent 65537. The CLI launch pins SHA-256 of the 384 public bytes. The reporter seals a versioned frame (193 bytes for basic coverage, 225 or 241 bytes with optional checks, plus 40 bytes when follow-up is requested) into a fixed 384-byte ciphertext with the platform provider using OAEP, SHA-256 and MGF1-SHA-256. It accepts no viewer-supplied paths, private keys, watch commands or rules.
- Sealed reports bind the controller, installation, approval revision, request, OS, time and coverage. They contain fixed category times and masks. No account, command, rule body, address, process name, filename or file content is part of the frame. The desktop holds the decryption key. No ordinary CLI, MCP, report, phone, support copy or archive method returns these details.
- The reporter holds recent notices in memory. A private request briefly stages a local request and an encrypted reply for the existing restricted SSH process. Message authentication uses the reporter's local Fleet key. The normal path removes the temporary files at the end of the exchange. A crash may leave a request or ciphertext until cleanup. Approval metadata, public key, local Fleet key and audit outcomes persist separately. Audit records identify requests and results, never alert categories.
- Follow-up puts a short-lived random value inside the initial encrypted frame. Later requests use a fresh ID and the public ID of the verified report. The only activity indication in each reply is a fixed-length HMAC-SHA-256 tag bound to the request, enrollment, approval and observation. The verified panel can recognize a quiet or changed response. No report frame, name, destination or category is returned by these checks. The short-lived value cannot decrypt another report. The presence of checks and their timing can still be visible in access logs.
- A viewer can open a packet once within 90 seconds, subject to an earlier permission or freshness cutoff. The reporter remembers up to eight pending packet digests and ciphertexts. On opening, the desktop rechecks identity and authorization and asks the same running collector to confirm that exact ciphertext. A restart, withdrawal or new parent grant invalidates pending packets. A withdrawn approval cannot erase information someone already saw or prevent an independent holder of a previously delivered ciphertext and private key from decrypting their copy.
- The privileged observer and tamper-resistant store remain separate work. These controls keep private review out of the ordinary AgentMeter interfaces. They do not turn a process running as the collector's own user into a trusted security boundary.

## Verification

[Separate-process test](../Tests/guard_processes.sh) runs the actual CLI approval, one watch owner and an independent recipient in disposable profiles. It checks that idle profile file sizes and modification times stay unchanged, that ordinary CLI and MCP tools exclude the notices and that withdrawal can complete while a request waits. The [hosted Linux test](../Tests/fleet_ssh.py) uses packaged software and a temporary, isolated loopback SSH server. Its synthetic viewer replaces the OS prompt only within that test. [The packaged test](https://github.com/Kit3713/AgentMeter/actions/runs/53088517265/job/164394413292) verified an independent access notice, repeat notification and withdrawal before reveal. See the [manual review checklist](https://github.com/Kit3713/AgentMeter/wiki/Private-review-checklist) for the checks that require a person.

[Portable checks](../Tests/Portable/GuardReviewTests.swift) exercise the actual watch, isolated Fleet installations and restricted request parser, a disposable independent recipient, mixed and malformed frames, wrong installation, offline and stale routes, older reporters, withdrawal before reveal and one-use confirmation. The test substitutes an in-process transport for SSH. [Sealing checks](../Tests/GuardSeal.py) verify independent decryption. [SwiftUI](../Tests/PrivateReviewViewTests.swift) and [Qt](../Tests/PrivateReviewPanels.h) exercise the presentation with test doubles. These checks do not establish that a real user's native authentication prompt works on every desktop. No live device survey, universal file-read detection or detection rate is claimed.
