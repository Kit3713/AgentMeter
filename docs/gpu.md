# GPU measurements

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

What a driver reports depends on the machine. The [platform matrix](measurement-audit.md#comparing-the-three-platforms) and [performance audit](audit-performance.md) describe the available counters. Check [Local AI](local-models.md) to distinguish a runtime from other AI clients.

On supported Macs, Performance shows whole-device GPU busy percentage separately from linked application and tool time. Sorting by GPU reveals per-process milliseconds per second. Linked time includes desktop rendering. Local AI counts only exact named model workers, excluding runtime app UIs, unspecialized servers, child tools and general GPU activity. A worker can be idle. Processes with generic names can escape detection. A positive worker reading alone cannot establish that a model is generating tokens.

The shared sampler compares consecutive readings for the same driver client, PID lifetime and queue count. Queues can overlap, so 1,000 ms/s is not a ceiling. Missing counters and warmup appear as a dash. Linux and Windows do not report these Apple counters. No privileged helper is installed.

In impact JSON, `gpuScope` classifies each row. `aiGPUMsPerSecond` covers all measured linked processes, `workerProcesses` counts identified workers and `runtimeGPUProcesses` counts those with usable readings. `runtimeGPUMsPerSecond` is absent without worker evidence. It can be zero for idle workers. The local process scope still includes runtime UIs for CPU, RAM and I/O troubleshooting.
