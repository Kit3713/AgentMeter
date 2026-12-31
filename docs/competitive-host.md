# Which agent is using my machine?

The closest released comparison for **session-level resource measurement** is agtop. For **finding a leftover server**, abtop and cctop offer shorter paths. AgentMeter connects process lifetimes, launch chains, storage growth and power evidence on a selected machine. The opportunity is to make the next decision easier and prove the answer on a repeatable workload.

This review started with [Awesome Agent Clients at e23cc68](https://github.com/arach/awesome-agent-clients/blob/e23cc684547c0311d244d24e2ded2032ff3621d6/README.md#L721-L743) and continued outside the list. “Released” means the workflow appears in the source of a published release. “Source only” means no release was verified for that comparison. The review inspected code and documentation. The first two checks below are proposals. The third informed the [0.9.3 Lab measurement](audit-lab.md). No competitor binaries were benchmarked.

## 1. Follow a busy branch after its parent exits

**Released.** [agtop 0.5.7](https://github.com/collectiveai-team/rust-agtop/releases/tag/v0.5.7) puts [match confidence, CPU, RAM, cumulative I/O and live rates](https://github.com/collectiveai-team/rust-agtop/blob/73f8f99bd1932e956cfdad19a4afe9f154a285f6/README.md#L21-L58) beside the session. [abtop 0.5.5](https://github.com/graykode/abtop/releases/tag/v0.5.5) [groups child listeners by project and session](https://github.com/graykode/abtop/blob/dfc4b212c1e90a2953960e7cca2e540fae56d79b/src/ui/ports.rs#L23-L40) and [jumps to a supported terminal](https://github.com/graykode/abtop/blob/dfc4b212c1e90a2953960e7cca2e540fae56d79b/README.md#L64-L74). [cctop 0.9.2](https://github.com/stefanprodan/cctop/releases/tag/v0.9.2) finds reparented listeners by [matching working directories to projects](https://github.com/stefanprodan/cctop/blob/da08bb882ec9a20de184d297c5ee070c183469e3/src/collect/orphans.ts#L42-L77). Two sessions in one project can share that hint. **Source only.** MemBot keeps a [last-known root](https://github.com/jimmymcjimbob/membot/blob/de6ab8ca3b6c19549a735d162237e12499f65037/Sources/MemBotCore/ProcessTree.swift#L131-L174) and [ten minutes of process history](https://github.com/jimmymcjimbob/membot/blob/de6ab8ca3b6c19549a735d162237e12499f65037/Sources/MemBotCore/History.swift#L12-L28).

AgentMeter’s [Execution tree](execution.md) already explains confidence and branch totals. Add a read-only **Previously linked** section showing a surviving helper’s last verified parent, age and short CPU, memory and write history. Keep the link in bounded memory. Stop crediting the old branch on detachment. Show listener scope only after the existing permitted check.

**Acceptance test.** Replay two sessions sharing a folder, a compiler, a surviving helper and a reused process ID. Reach the surviving helper in two selections from the resource spike. Require zero cross-session assignments, zero duplicate bytes and no inherited history after ID reuse. Match results in the CLI and both desktops on an authorized headless reporter. Exclude stale samples from live totals.

## 2. Explain the cost of removing growing files

**Source only.** Agentinel’s [cache and model categories](https://github.com/0x0funky/Agentinel/blob/3b9fc8662d88dcc9f60ef082905c6d054cfdcd74/agent_monitor/disk.py#L29-L82) distinguish regenerating a cache from downloading a model again. Its [growth report](https://github.com/0x0funky/Agentinel/blob/3b9fc8662d88dcc9f60ef082905c6d054cfdcd74/agent_monitor/disk.py#L253-L305) makes those consequences easy to find.

AgentMeter’s [Storage overview](storage.md) already measures allocated growth, retained categories and same-period writers. Rank positive changes by allocated bytes across comparable categories. Add **Rebuild**, **Download again**, **Preserve user data** or **Unknown** with the evidence behind each hint. Keep logical size, allocated space, process writes and drive wear separate. Avoid promising reclaimable bytes or deleting files.

**Acceptance test.** Replay a 10 GB overwrite with zero retained growth, a 4 GB model download, a 1 GB build cache, a hard link and a partial scan. Rank the model first, count the link once within its inventory and preserve the last complete baseline. Require the same order, time window and uncertainty remotely without transmitting paths.

## 3. Compare local model output per unit of energy

**Released specialist benchmark.** [AIPerf 0.15.0](https://github.com/ai-dynamo/aiperf/releases/tag/v0.15.0) joins [GPU telemetry over a profiling interval](https://github.com/ai-dynamo/aiperf/blob/d0bc7f36a578db20ecffea175d90e47e1e77b519/src/aiperf/metrics/energy_efficiency_analyzer.py#L230-L244) with [output tokens to calculate tokens per joule](https://github.com/ai-dynamo/aiperf/blob/d0bc7f36a578db20ecffea175d90e47e1e77b519/src/aiperf/metrics/energy_efficiency_analyzer.py#L305-L324). That workflow answers which configuration produced more output for its energy budget.

AgentMeter’s [Model lab](laboratory.md) compares throughput and sums exporter-attributed request Wh. Version 0.9.3 adds **output tokens/J** when evidence matches. The energy scope differs from the GPU profiling interval above. Divide total output tokens by `3,600 × total Wh` over the same eligible successful requests with known output and positive request energy reported by the exporter. Check how many records qualified and review failures, scope and latency before choosing a configuration. Keep failed-request energy in the overall Wh total. A [host or process power estimate](power.md) cannot supply per-request joules.

**Arithmetic check.** In one build summary, two eligible requests deliver 100 tokens at 0.01 Wh and 900 at 0.04 Wh. Expect 5.56 tokens/J. A failed request at 0.01 Wh brings total energy to 0.06 Wh without changing efficiency. A completion with missing energy leaves coverage at two of four requests. Suppress the comparison for incompatible scopes and show unavailable on older reporters without matching evidence.

[Return to the cross-tool comparison](competitive-research.md)
