# Verification for AgentMeter 0.9.6

[Release source](https://github.com/Kit3713/AgentMeter/tree/a8ecd37e50c8f5bd95e7934f75bcb8fa08a97729) · [Build checks](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799) · [How to pair](private-alerts.md) · [Prior coverage and measurements](verification-0.9.5.md)

## Mac identity check

**Problem.** In 0.9.5 a Mac could temporarily deactivate AgentMeter when presenting the system authentication panel. The viewer treated the focus change as a reason to cancel the very check the operator had just requested. A short loss of focus is insufficient to distinguish system UI from leaving the app.

**Correction.** Only a pending system challenge can survive that handoff. The [Mac implementation](../src/PrivateReviewApple.swift) cancels on activation of another application except recognized system authentication helpers. The helper identity cannot authorize any operation. A fresh successful macOS device-owner check is required. The viewer waits up to two seconds for its original visible window to regain focus after the callback. It never brings itself forward. Failure leaves the report locked.

The [presentation layer](../src/PrivateReviewView.swift) checks the selected installation, connection, window and expiry. It still hides open details on focus loss. A switched computer, missing permission, expired packet or dismissal prevents review. A different app, a hidden viewer or sleep can end the operation. Session recipients last until AgentMeter quits. There is no silent alert export or extension of the original reporter grant.

## Candidate test results

| Test | Result | Boundary |
| --- | --- | --- |
| [Mac desktop and CLI](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799/job/164696037943) | 1,068 Swift tests passed. The separate native dashboard suite passed all 36 checks, including the focus handoff cases. | Synthetic verification cannot reproduce every OS dialog. |
| [Linux shared tests](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799/job/164696037743) | 1,059 tests passed. A separate reader and one reporter verified a sealed-only response, one use and withdrawal. | The fixture uses controlled files and identities. |
| [Packaged Linux](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799/job/164696037993) | A restricted SSH connection delivered repeated notices. Withdrawal prevented opening. | Isolated loopback networking and a test recipient. |
| [Windows event delivery](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799/job/164696037910) | Six of six invented records reached the test channel filter. All 18 controls were excluded. | No real Security channel subscription was tested here. |
| [Windows desktop](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799/job/164696037937) and [Mac Qt](https://github.com/Kit3713/AgentMeter/actions/runs/53184663799/job/164696038049) | Both passed the desktop and Fleet workflows. The Windows setup matched the staged program. | This is separate from a live Windows Hello or Linux polkit test. |

The Apple silicon ZIP and PKG contained identical app files. Both passed notarization, stapling and Gatekeeper checks. The app and CLI declared macOS 14.0 as the minimum. The only difference between the [signing checkout](https://github.com/Kit3713/AgentMeter/commit/39326c2810ded4f8176c1a94ac4208790e7dbe3f) and the [release revision](https://github.com/Kit3713/AgentMeter/commit/a8ecd37e50c8f5bd95e7934f75bcb8fa08a97729) was a test assertion that now waits for the one-use packet to be released after opening. All production and packaging inputs matched.

## Interactive check

A person using the signed Mac candidate completed the system prompt and confirmed that the session fingerprint appeared. They reported seeing the timed review screen for both Linux and Windows. Ordinary scoped reads worked with both reporters and exposed no private report fields.

The separate reporter journals did **not** establish both end-to-end openings. At the release check, one reporter recorded one export and the other recorded none. The protocol normally checks a packet twice, including the final authorization check. A person’s observation and a reporter’s receipt describe different parts of the interaction. Keep [the live path check](https://github.com/Kit3713/AgentMeter/issues/21) open. No alert contents, host identifiers or credentials were collected for this check.

## How to verify

1. Run `bash Tests/dashboard.sh` on a Mac. [Private review fixtures](../Tests/PrivateReviewViewTests.swift) exercise handoff and return during setup, local review and remote opening. The tests include dismissal, changed selection, denial, revocation, failure to regain focus, focus loss outside the challenge and expiration while the prompt is open. Successful remote opening consumes the packet and releases its handle.
2. Run `swift test --filter GuardReviewTests` to exercise the Fleet permission boundary with disposable installations. [Native recipient tests](../Tests/PrivateReviewAppleTests.swift) check system UI identification and key interoperability. These tests use synthetic keys and do not assert that a person authenticated.
3. Complete the [manual checklist](https://github.com/Kit3713/AgentMeter/wiki/Private-review-checklist) on the intended desktop. A sealed result can be quiet. Validate that the viewer can actually open it and that it hides when the app loses focus. Keep notices, fingerprints and personal identifiers out of public evidence.

## Limits

The update does not change what a reporter can observe. Windows file-access notices depend on existing auditing and permissions. Mac file access via Endpoint Security remains unavailable. Linux notices cannot identify the application that read a file. A connection and a nearby notice do not establish an upload. [Platform coverage](security-coverage.md) and [operator follow-up](https://github.com/Kit3713/AgentMeter/issues/21) track outstanding work.
