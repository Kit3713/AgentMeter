# What should an AI activity monitor watch?

**Decision for 0.9.2** · Put a per-app review under [Diagnostics → Privacy & permissions](ai-privacy.md). Start with what was observed, what evidence backs it, and one next step. Keep saved rules, observed behavior and operating system controls distinct. No universal privacy score.

## What people are trying to find out

Developers ask whether excluding a folder covers indexing as well as chat, whether a monitor that reads usage logs creates another copy of their conversations, and whether telemetry can disclose private work. These are examples of questions, not measurements of frequency or proof of misconduct. [GitHub community discussion](https://github.com/orgs/community/discussions/113696) · [Cursor community discussion](https://forum.cursor.com/t/excluding-files-from-ai/137134) · [Discussion about session readers](https://github.com/orgs/getagentseal/discussions/62) · [Claude Code community discussion](https://www.reddit.com/r/ClaudeCode/comments/1x1cnpn/about_telemetry/)

For this review we compared those questions with provider documentation, OS interfaces and the counters already available to AgentMeter. We ranked each check by the consequence of a mistake, the strength of available evidence and whether a user can act on it without creating another sensitive log. These are product judgments.

## Highest priority

### Did a supposedly local task run somewhere else?

An installed model runtime alone tells us little about where inference ran. Ollama can run cloud models. LM Studio can operate offline and can also expose a server to the local network. [Ollama cloud](https://docs.ollama.com/cloud) · [Ollama configuration](https://docs.ollama.com/faq) · [LM Studio offline use](https://lmstudio.ai/docs/app/offline) · [LM Studio network serving](https://lmstudio.ai/docs/developer/core/server/serve-on-network)

**Show now.** A dedicated local usage feed can supply an explicit remote execution marker. Count those records separately over 24 hours. Surface a server listening beyond loopback for review. Show Ollama’s saved cloud switch independently. A client connection, server listener, download and remote inference are four different events. A remote marker does not establish which data was sent or who received it.

**What to check.** Review the model, service account, server binding, authentication and optional cloud features. For an unexpected listener, first confirm whether other people or apps are meant to connect. A firewall or container can prevent access to a listener. Loopback does not authenticate a caller.

### Could private work end up in a log, integration or feedback report?

Some client settings control whether detailed request data, input text or tool information enters observability systems. Feedback workflows can separately include a conversation and transcripts from helpers. Product analytics, diagnostic export and a user-initiated report have different controls. [Claude Code monitoring](https://code.claude.com/docs/en/monitoring-usage) · [Claude Code data usage](https://code.claude.com/docs/en/data-usage) · [Gemini configuration](https://geminicli.com/docs/reference/configuration/) · [Codex configuration](https://learn.chatgpt.com/docs/config-file/config-reference)

**Show now.** Prioritize settings that enable prompt, response, tool-content or raw request logging. Identify local history, cleanup and analytics preferences when explicitly supplied. Show only a fixed choice such as enabled or disabled. An enabled content switch still needs a working logger or export destination to send anything. A disabled client preference cannot establish an account’s training or retention policy.

**What to check.** Confirm the active project, launch environment and organizational policy. Review the content of a feedback submission inside the original app. Check the account’s retention and model-improvement controls separately. [ChatGPT data controls](https://help.openai.com/en/articles/7730893-data-controls-in-chatgpt) · [Gemini CLI data notice](https://geminicli.com/docs/resources/tos-privacy/)

### What did the agent delegate?

An agent may use a provider-hosted web tool, a local client tool, a hook that runs after an action, or a connected service. A client tool call is a request. The client may deny it, execute it, or return an error. Server-side tools can operate without a corresponding child process on this computer. [Tool execution model](https://platform.claude.com/docs/en/agents-and-tools/tool-use/how-tool-use-works) · [Web search](https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-search-tool) · [Web fetch](https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-fetch-tool) · [Claude Code hooks](https://code.claude.com/docs/en/hooks) · [Gemini hooks](https://geminicli.com/docs/hooks/)

**Show now.** Count recorded tool requests and provider-reported searches and fetches separately, including reporting coverage. Do not add them together. Show observed shells, build tools, transfer clients, browsers, version control, archivers and script runtimes as categories. Show a separate indication if a verified child process had an established TCP connection beyond loopback. A running shell does not reveal the command and a connection does not establish an upload.

**What to check.** Review enabled hooks, automatically approved integrations and the exact account the connector uses. A connected app can operate with its own grants even if the local command environment is constrained. [Connected apps](https://help.openai.com/en/articles/11487775-connected-apps-in-chatgpt) · [Model Context Protocol tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)

### What other files or context could have been included?

Editor context, code indexing, a project trust decision and a shell’s file access can differ. Cursor describes processing code for indexing. GitHub documents the scope and limitations of content exclusion, including differences across tools. [Cursor data use](https://cursor.com/data-use) · [Cursor ignore rules](https://cursor.com/docs/context/ignore-files) · [GitHub content exclusion](https://docs.github.com/en/copilot/concepts/security-governance-and-network-settings/content-exclusion)

**Show now.** Highlight extra writable locations, broad filesystem access, automatic approvals and command networking where supported. Show linked process activity, including child writes, and token counts as indications of scale. Distinguish input from cached context. Avoid claiming a particular source file was read, indexed or sent. Audio token counts identify an audio modality. They cannot tell a recording from a microphone. [OpenAI token accounting](https://developers.openai.com/api/docs/guides/token-counting) · [Codex permission profiles](https://learn.chatgpt.com/docs/permissions) · [Claude Code permissions](https://code.claude.com/docs/en/permissions)

**What to check.** Review the trusted workspace, editor context, index exclusions and permissions of the app that launched the task. Use a separate test project containing only synthetic data to validate a workflow. A model answering that it did not read a file is weak evidence.


## Platform reality

| Platform | Useful evidence without new privileges | Important limits and user control |
|---|---|---|
| macOS | Known app bundles can declare a reason to request the camera, microphone, screen, files or automation. A one-shot check can classify TCP sockets for accessible process lifetimes. | A purpose string is only a declaration. The user can review grants in Privacy & Security, including the terminal or editor. Apple's process inspection interfaces can change. Coverage is best effort. [Protected resources](https://developer.apple.com/documentation/bundleresources/protected-resources) · [Privacy & Security](https://support.apple.com/guide/mac-help/mchl211c911f/mac) · [Apple process interfaces](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h) |
| Windows | Known MSIX packages can declare device, file, capture, account and network capabilities. Process ownership and lifetime can be checked against the TCP table. | Traditional desktop apps are subject to different controls. A Win32 product record proves neither a permission nor publisher authenticity. Process transfer rates include files, networking and devices. Check Privacy & security and working-folder permissions. [Package capabilities](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/app-capability-declarations) · [Desktop app controls](https://support.microsoft.com/en-us/windows/privacy/windows-desktop-apps-and-privacy) · [TCP ownership](https://learn.microsoft.com/en-us/windows/win32/api/iphlpapi/nf-iphlpapi-getextendedtcptable) |
| Linux | Specific Flatpak packages declare filesystem, socket, device and network requests. A matching user and network namespace may allow linking socket metadata to a process. Headless service evidence is useful even when process details are missing. | Desktop portals and overrides can change effective access. Review the service user, mounts, devices and container isolation on the host. The current snapshot intentionally skips inaccessible processes and other namespaces. The kernel documents limitations of the proc TCP interface. [Flatpak permissions](https://docs.flatpak.org/en/latest/sandbox-permissions.html) · [Snap interfaces](https://snapcraft.io/docs/explanation/interfaces/all-about-interfaces/) · [Linux file descriptors](https://man7.org/linux/man-pages/man5/proc_pid_fd.5.html) · [Linux TCP tables](https://docs.kernel.org/networking/proc_net_tcp.html) |

## What to build next

1. **Change review.** Let the user save one local baseline of fixed choices, then highlight new access since the last review. Compare only the same installation and application scope. Require explicit retention, deletion and a visible coverage gap if the account changes. Prioritize newly enabled prompt export, new broad write access and listeners newly visible beyond loopback.
2. **Tool outcomes.** Accept official, content-free event counts for requested, approved, denied, executed and failed operations, with a stable deduplication key. Keep server and client execution separate. An explicit completion event would be stronger evidence than a process launch. Do not assume a missing completion means failure.
3. **Per-project safeguards.** Offer an opt-in check inside a chosen project for the presence and coverage of supported exclusion policies. Explain which surfaces each applies to. Keep names, patterns, paths and contents on the owning computer. Avoid claiming that an exclusion prevents every access route.
4. **Retention and connection trends.** Compare already-consented storage measurements for growth and elapsed time. Add automatic network summaries only with a separate opt-in, a short retention window, a clear off switch and measured overhead. Keep the controller limited to the same anonymous categories and counts.
5. **Provider-side receipts.** If a provider publishes a supported account or organization audit feed, show its policy source, observation date and scope. Local processes alone cannot show cloud retention, data deletion, training, employees’ access, connector-side actions or which personal files were transmitted.

## Privacy cost of monitoring

Opening Diagnostics should not create another transcript or contact a model provider. The implementation uses an explicit review, fixed preference and metadata locations, bounded numeric archive reads, short-lived Fleet authorization and a redacted copy action. It does not record clipboard contents, keystrokes, screen pixels, audio, network packets, visited URLs, arguments, environment contents or personal paths in the review. No OS grant database is copied. No connection is opened to a discovered service.

Fleet needs a separate decision. The ordinary shared report still shows the activity it already contained. A detailed review requires both Insights and AI privacy access. An existing Insights grant alone cannot start disclosing these new settings. See the [review guide and limitations](ai-privacy.md).
