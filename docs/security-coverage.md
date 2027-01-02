# AI security threat model and coverage

[Security project](https://github.com/users/Kit3713/projects/1) · [0.9.5](https://github.com/Kit3713/AgentMeter/issues/33) · [Current release](https://github.com/Kit3713/AgentMeter/releases/latest)

The goal is to help an ordinary user investigate what software they chose to install can access and what it actually does. Apply the same rules to mistakes, hijacked agents, third-party tools, local runtimes and vendor applications. Intent and vendor identity cannot substitute for evidence.

**Earlier coverage.** Version 0.9.5 introduced a dedicated workspace, opt-in comparisons, first-review checks and [private notices](private-alerts.md) from supported OS sources. AgentMeter remains an observation tool. Blocking and a privileged service remain open work.

**0.9.7 background alerts.** [Related observations](security-0.9.7.md) can trigger an opt-in background warning. [Fleet Connect](private-alerts.md) separates generic notifications from opening protected evidence. [Program access](agent-access.md) controls the app’s data interfaces. These additions leave the underlying limits on attribution, process coverage and OS visibility in place.

## What a review can establish

| Concern | 0.9.5 checks | Evidence still required |
| --- | --- | --- |
| SSH, cloud credentials, cookies, keychains and environment files | Selected explicit settings can name sensitive file categories. The settings review never follows paths in a rule. A separately opted-in watch can receive Linux access notices or request narrowly matched, preconfigured Windows audit events for fixed user locations. | Actor and successful read attribution, keychain visibility, real Windows audit delivery and a Mac access source are unverified. A permission or write total is insufficient. |
| Device identity, security hardware and installed security software | Offline synthetic tests recognize three distinct signals in a verified process tree within 60 seconds. | Separate live signal delivery for each API and OS. Access to a device interface cannot establish which value was requested. |
| Startup, trust, hosts, proxy and agent settings | Some recognized write rules and saved sandbox, approval or proxy settings can warrant review. The private watch receives OS notices for selected settings areas. | Confirmation of specific content changes and the identity of the writer. Directory and metadata notifications alone cannot supply either. |
| AgentMeter itself | Selected write selectors naming AgentMeter can be flagged. The private watch includes Fleet policy changes. | Independent runtime integrity evidence and a tamper-resistant store. |
| MCP packages and tools | Recognized local package runner references can be classified as exact, floating or unknown. | Evidence of installed code changes, tool-description changes or activity on a remote server. An exact version cannot guarantee safe code. |
| Local models and child processes | Sampled child categories, non-loopback TCP observations and reported remote execution where supported. Private review can flag AI-linked listeners and child connections on the first and later checks. | Proof of model-file integrity, execution of a specific payload, attribution across delegated work and evidence of actual transfer. |

An explicit saved rule can refer to a harmless example. Exceptions, active profiles, organization policies and the OS can change effective permissions. Coverage varies with the client, OS, runtime and current user. No measured detection probability or ranking of threats is available.

## First use

Evaluate supported high-risk settings on the first explicit privacy review, then on every eligible review. A watch baseline is a reference for differences. It never clears existing warnings. Label newly visible evidence separately from proved changes. Revocation, missing samples and an installation change must not become reassuring zeroes. No review can reconstruct activity that preceded observation.

## Trust and disclosure

- Trust the OS kernel and the installed build. A future privileged service would also become part of the trusted system. A compromised administrator can invalidate the evidence.
- Treat hook claims as context only. Require OS evidence for attribution. A missing hook, lost event, unsupported signal or failed read is a limit on coverage.
- Normal provider traffic may carry sensitive data. A connection cannot identify encrypted contents or what happens on a vendor's systems. Work transferred to an unobserved program, activity between samples and deliberate evasion may go unseen.
- Keep new watch comparisons in memory. Do not retain rule bodies, command arguments, credentials, identifiers or private file paths in the comparison. Current Fleet summaries, scoped configuration reviews and future incidents are separate. Private review uses a dedicated desktop verification step, short in-memory retention and a separate revocable Fleet approval. CLI-only reporters use Fleet Connect for viewing. Ordinary agent interfaces must never receive it.
- Future observer work must stay opt-in, use the smallest necessary privileges, disclose collection and avoid default telemetry. Do not add blocking without a separately reviewed design and live validation.

## How we checked Windows event delivery

In the [Windows delivery test](https://github.com/Kit3713/AgentMeter/actions/runs/53089890822/job/164398755781), a dedicated temporary provider emitted 24 synthetic records. The receiver accepted all six matching records and rejected all 18 controls. The controls used other object names, object types and access rights. The test exercised real Windows delivery and the [same numeric field decoder](https://github.com/Kit3713/AgentMeter/blob/a12c886f9f59af44a3fa98ec46218ff648e5b45f/SharedCore/GuardAccessWindows.c) that the development build uses. It never opened the Security channel or any named object. This result cannot establish whether a real system has the necessary audit policy, rights or event coverage.

## Evidence required to expand coverage

For each OS publish the OS build, permission level, supported source, exact test scope, positive and negative controls, losses, false positives, CPU, memory, disk overhead and delay. Report failed or unsupported operations separately. Test across vendors, direct clients, local model helpers, unknown programs, selected hosts, headless reporters and stale or revoked connections.

[Offline rule examples](https://github.com/Kit3713/AgentMeter/blob/v0.9.4/Tests/ObserverScenarios.swift) · [Platform work](https://github.com/Kit3713/AgentMeter/issues/19) · [First-run verification](https://github.com/Kit3713/AgentMeter/issues/20) · [Private human review](https://github.com/Kit3713/AgentMeter/issues/21)
