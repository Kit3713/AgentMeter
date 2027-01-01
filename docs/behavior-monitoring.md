# AI behavior monitoring

The [security roadmap](../TODO-0.9.4.md) tracks approvals, remaining engineering and required live tests.

**Version 0.9.4 explains monitoring coverage. The source checkout includes an offline demonstration. Live behavior alerts are still in development.** AgentMeter does not block activity, run security scans, add privileges or send incident telemetry. Keep your existing OS protections enabled.

## Private alerts in 0.9.5 development builds

[The private review guide](private-alerts.md) explains the opt-in native configuration watches, limited sensitive-access sources and sampled TCP notices. Select a CLI-only machine in Fleet Connect to review its encrypted summary. The ordinary CLI can configure the collector but cannot display those notices. The separate offline rule replay below cannot establish that an actual program performed a device survey.

## What a user can check

Select this computer or a managed computer and open [Security & Privacy](security-0.9.5.md) in development builds or **Diagnostics → Privacy & permissions** in 0.9.4. Check **Monitoring coverage** for the source and limits of each observation. A saved headless sample and a dashboard sample can have different ages. The machine running the dashboard cannot fill gaps in another machine's report.

```sh
agentmeter doctor --json
agentmeter doctor --privacy --json
agentmeter doctor --machine studio --privacy --inspect --json
```

Replace `studio` with a [managed computer](fleet-management.md). A private remote review needs a direct enrollment with both `insights` and `ai-privacy`. Existing grants are unchanged. Coverage appears under `observerCoverage` and includes six sensors. Process trees, TCP connections and configuration checks are snapshots. The remaining entries say whether OS events, hooks and destination flows are available. A snapshot can miss a brief task. An empty report, old reporter or lost permission cannot prove a host is safe.

A current Fleet reporter sends one optional classification of its process sample. The controller computes the display from that classification, authorized observations and their timestamps. Older reporters can omit the field. A cache hit keeps the original sample age and respects grant expiry. The [coverage tests](../Tests/Portable/AIObserverCoverageTests.swift) include a separate headless host, stale and legacy reports, invalid metadata, denied access and revocation.

## What the rules can establish

A mistaken instruction, an agent acting on untrusted text, a local integration, a vendor application and a tool launched by a local model can produce the same evidence. The rule engine receives no provider or model name. **The OS adapter must still establish which process tree to watch.** Supporting a new application at the rules layer does not automatically discover it on a machine.

The [rules](../src/Engine/AIBehavior.swift) apply to the first eligible event. There is no learning period that can label a high-risk action normal. No pre-installation behavior can be reconstructed. An inventory of pre-existing settings is a separate check. It cannot identify who made a change or when.

| Evidence in the synthetic test | Result | Limit |
|---|---|---|
| One device identifier, security hardware or security product query | Low priority | Ordinary software may check device capabilities. Repetition of a single category cannot become a survey. |
| All three distinct query categories from one verified tree within 60 seconds | High priority, correlated | This is the synthetic Umber Finch scenario. It establishes a pattern in supplied events. It cannot establish motive, values retrieved or transmission. |
| Observed read in an SSH, browser, keychain, cloud configuration or environment-file category | High priority | The category cannot establish what the file contained. An open or a hook claim alone is insufficient. |
| Sensitive read followed by a previously unseen destination within 60 seconds | Critical review, correlated | The ordering cannot establish that data left the machine. Destination novelty requires separate evidence. |
| Startup, root certificate, proxy, hosts or agent permission change | High priority | A reviewed administrative action can be legitimate. |
| Change to AgentMeter protections | Critical review | Requires evidence of the change. No automatic recovery or blocking. |
| Change to an MCP integration or a new destination alone | Medium or low priority | A remote service may change without any local event. |

The 60-second window is an engineering choice. It is inclusive and measured in reporter Unix seconds. A gap, expired evidence or reuse of a PID with another birth stamp breaks the chain. At most 128 process roots retain pending correlations per engine. A saturated count or capacity limit marks the batch incomplete. Direct observations are counted once. Correlated findings cite the same observations and must never be added to that total.

## Evidence boundaries

- The [hook parser](../src/Engine/AIHookClaim.swift) accepts a limited set of Claude Code and Codex lifecycle events. It retains the client, event phase and coarse tool class only. Tool arguments, commands, transcript paths, responses and session IDs stay out of the result. No live hooks are installed by this work. A missing or late hook is a coverage issue.
- The [optional recorder prototype](../Observers/Shared/ObserverReview.swift) defaults to zero stored records. An opted-in review can retain at most 64 categorical observations per verified tree. A high or critical finding can return an in-memory snapshot. No files, secrets, memory dumps or binaries are copied. The application never persists that buffer. The test instance must be revoked when its authority ends.
- Agent-facing tools, ordinary CLI commands, support copies and existing Fleet grants receive no incident stream or recorder contents. Coverage and the established [AI privacy report](ai-privacy.md) remain distinct from incidents. A future human review path needs separate OS authentication and a dedicated, expiring Fleet permission. Running a privileged command alone cannot distinguish a person from an agent with equivalent rights.
- The design trusts the kernel, authenticated observer and installed build. It cannot establish what a provider does remotely, inspect encrypted content, identify an unwatched handoff, or reliably detect inappropriate data mixed into normal provider traffic. A compromised privileged account is outside the trust boundary.

## Reproduce the demonstration

Run `python3 -B Tests/observer_scenarios.py` from the source checkout with Swift and Clang installed. Windows can use `python`. The [scenario runner](../Tests/ObserverScenarios.swift) compares five invented labels and separate process lifetimes, then exercises other sensitive behaviors, benign controls, revocation, gaps and bounded recording. It does not make device queries, read credentials, modify system settings or connect to a destination.

| Platform | Development evidence | Remaining live proof |
|---|---|---|
| [macOS](../Observers/macOS/README.md) | Opt-in vnode configuration notifications and an unlinked Endpoint Security compile check | Entitlement, signed extension, consent, real notification delivery, identity-query visibility and separate network-flow evidence |
| [Windows](../Observers/Windows/README.md) | Directory and registry notifications, a cooperative helper check, an audit model and [synthetic native delivery](https://github.com/Kit3713/AgentMeter/actions/runs/53089890822/job/164398755781) | Authorized event collection, reliable coverage of supported builds and additional signal sources |
| [Linux](../Observers/Linux/README.md) | Inotify configuration notices and independent reads of seven synthetic targets across four access categories | Verified kernel source, supported kernel configurations, account scope and loss accounting |

A successful replay tests the decision made **given the evidence**. It does not show that any platform supplied that evidence. Before a live release, each supported sensor needs a harmless end-to-end test on that OS, normal-session negative controls, failure and loss tests, and cost measurements for CPU, memory, latency and disk writes. Release notes must list unavailable signals. No percentage of attacks detected can be inferred from these fixtures.
