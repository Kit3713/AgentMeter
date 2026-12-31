# System and driver checks

Select the computer, then open **Diagnostics → System & drivers**. Open **Update Center** on the same tab to check software releases. The [AI privacy review](ai-privacy.md) is a separate, explicit check in Overview.

```sh
agentmeter doctor
agentmeter doctor --json
agentmeter doctor --machine studio --json
agentmeter doctor --machine studio --inspect --json
agentmeter manage inspect studio doctor --source live --json
```

The selected-machine command reads existing reports. For a current driver
inventory, use one of the last two commands with an active **Insights** grant on an
enrolled AgentMeter 0.9.0 or newer machine. A headless reporter uses the same
checks. An older or offline reporter can still supply basic historical
resource readings. Check the source, observation time and freshness before
acting. The controller uses only the selected machine’s evidence.

The system check reads local metadata. It never starts a benchmark, creates
a compute context, runs package commands, downloads a driver or installs an
update. The separate `doctor --refresh` option can contact public application
release catalogs from the controller. Those catalogs do not establish which
graphics driver is right for a particular device.

## Check software versions

```sh
agentmeter doctor --refresh --json
agentmeter doctor --machine studio --refresh --json
agentmeter update --refresh
```

The first two commands query the same [28 fixed public release feeds](../src/Engine/ReleaseHTTP.swift) from the viewing computer. The selected reporter supplies its own supported version and driver fields if authorized. The catalog request sends no installed-version list or machine report. Like any direct web request, it exposes the requesting connection’s address to the publisher.

| Software | Public reference |
| --- | --- |
| AgentMeter, Ollama, llama.cpp, Zed, GPT4All and GitHub Copilot CLI | Latest stable GitHub releases, checked against each repository and tag |
| Claude Code, Codex CLI, Gemini CLI and OpenCode | Public npm package releases. OpenCode major-version changes require manual review. |
| vLLM and MLX LM | Current PyPI release metadata |
| LM Studio | Version in the official download page’s changelog link |
| Visual Studio Code | Microsoft’s stable version list |
| Cursor | Cursor’s stable Apple silicon release for Mac comparisons |
| [Grok CLI](https://docs.grok.com/build/whats-new) | xAI’s legacy stable (1.x), unified (2.x) and unified Windows (2.x) feeds. Choose using installed release and OS. |
| [Antigravity CLI](https://antigravity.google/cli/install.sh) | Google’s release manifests for Mac and Linux on arm64 or x86-64, and Windows on x86-64. Select by OS and CPU. Verify the manifest’s artifact name, version and digest format. The check downloads no installer. |
| Antigravity, Antigravity IDE, Claude Desktop, Gemini Desktop and ChatGPT | Matching [Homebrew cask metadata](https://formulae.brew.sh/docs/api/) on the Mac comparison channel only. A package listing can lag an app’s internal updater. |

AgentMeter identifies supported installations through local metadata. A missing result can mean the tool is installed in a different location. A newer public version may belong to a different distribution channel. Check the source and installed version before deciding to update. The final command above checks GitHub for AgentMeter alone. Supported tool installations have a separate [reviewed update action](verified-updates.md#start-a-tool-update). Codex Desktop and Windsurf have no automatic release comparison in this version. A desktop app, IDE, CLI, and web account can share a brand and still have separate release numbers.

The [fixed ID list](../src/Engine/DeveloperDiagnostics.swift) covers AgentMeter and 23 tools. The list of detected tools depends on installation evidence. A signed launcher without reliable release metadata can appear as **Version unknown**. AgentMeter never assigns it the version of a similarly named app. A version detected at a known path does not establish that every shell uses that copy.

- [Mac](../src/Engine/AppleToolInventory.swift) checks known bundle identifiers, executable names and metadata in system and user Applications folders. Signed native Antigravity and Grok CLI layouts are distinct from desktop apps.
- [Windows](update-windows-tools.md) checks package families, product metadata, selected installer registrations and launchers.
- [Linux](../src/Engine/LinuxToolInventory.swift) checks supported installed Debian packages, selected native launchers, recognized editor and application layouts, and bounded package metadata. Arbitrary AppImages, custom prefixes, containers and other users’ environments may be unobserved.
- [Shared readers](../src/Engine/DeveloperTools.swift) handle known Homebrew, npm and Python layouts. These inspections read bounded records without executing third-party version commands.

The viewer uses numeric stable version components and avoids ranking incompatible release schemes. A newer entry is evidence of a published version. It cannot guarantee a compatible installer or justify a downgrade. [Parser tests](../Tests/Portable/ToolUpdateTests.swift) reject misidentified catalogs, foreign domains, malformed releases and cross-platform substitutions.

## Check the Antigravity CLI on a Mac

A normal inventory uses metadata and any current local receipt. An explicit **Recheck version** or `agentmeter update --tool agy --inspect` can ask a recognized, signed launcher for its version. A complete inventory recheck can do the same. A publisher refresh by itself, a privacy check and routine polling cannot request that execution.

The [version reader](../src/Engine/AppleAgyVersion.swift) checks the signature, owner and file identity, uses an empty temporary home and working directory, disables automatic updates and restricts file access. Network requests, file writes and launching child tools are denied. The attempt has a two-second deadline. The reader accepts a short numeric release and checks the file identity again. If the restricted check fails, there is no unrestricted retry. A valid local receipt can supply the version for less than 24 hours while the file still matches.

For a selected Mac the same step requires a live request, a compatible reporter, the administrator role, `insights` and `tool-updates`. A reader with only Insights can receive available inventory. A missing or unsupported version stays unknown. An inventory result grants no update permission.

## Read the results

In JSON, `doctor.system` holds the operating system, architecture and
available evidence. Build and driver versions are strings. Numeric limits
and swap sizes are counts and bytes. Missing measurements are omitted.
`display.rows` supplies the same **System** and **Drivers** descriptions for
the desktop clients. Display rows are generated on the viewing machine.
Device names, product identifiers, serial numbers, user paths and package
lists are excluded.

### macOS

- The macOS release and build identify the installed graphics driver
  environment. Review **System Settings → General → Software Update** for
  updates. AgentMeter does not assign a separate graphics package version.
- The check reads the presence of Metal plug-in metadata in the I/O Registry.
  It does not create a Metal device. On Apple silicon with this metadata,
  “eligible” uses Apple’s documented OS and processor requirements. For exact
  support on the selected GPU, open **System Information → Graphics/Displays**.
  See [Apple’s Metal support table](https://support.apple.com/en-us/102894).
- A recent Software Update preferences snapshot can provide a recommendation
  count. A single recognizable macOS offer may also provide a release or
  build. A recommendation can include other Apple software. The preferences
  format is an implementation detail and can vary by OS version. AgentMeter
  keeps only a recognized list from a successful check within 24 hours and
  drops inconsistent counts. [Munki’s release notes](https://github.com/munki/munki/releases)
  document the same recommendation cache.

### Windows

- The NT version and build describe the operating system. Windows releases
  can share a major version. Use the build to distinguish them.
- The display entries cover up to eight present Plug and Play adapters.
  Identical vendor, version and problem combinations share one row. An
  installed package’s version can differ from a vendor’s download label.
  See [Microsoft’s driver version property](https://learn.microsoft.com/en-us/windows-hardware/drivers/install/devpkey-device-driverversion).
- A driver problem includes its Device Manager code. A restart request can
  come from a display adapter, Windows servicing or Windows Update. Save work,
  review **Device Manager → Display adapters** and check Windows Update.
  [Device status](https://learn.microsoft.com/en-us/windows/win32/api/cfgmgr32/nf-cfgmgr32-cm_get_devnode_status),
  [code 14](https://learn.microsoft.com/en-us/windows-hardware/drivers/install/cm-prob-need-restart)
  and [pending system restart checks](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/list-of-prerequisite-checks#pending-system-restart)
  describe these signals.
- AgentMeter never starts a Windows Update search to count missing drivers.
  Review **Windows Update → Advanced options → Optional updates** or the
  hardware vendor’s supported driver channel.

### Linux

- The distribution comes from a recognized [OS release ID](https://www.freedesktop.org/software/systemd/man/latest/os-release.html).
  The running kernel uses the numeric release prefix. Custom kernel labels are
  excluded. A container may see its own userspace and the host’s kernel.
- The driver inventory checks the fixed NVIDIA, AMD, Radeon, Nouveau, i915 and
  Xe [kernel module entries](https://www.kernel.org/doc/html/latest/admin-guide/abi-stable.html).
  A module may lack a separate version, especially for in-tree drivers.
  A loaded module alone cannot confirm a usable accelerator. Check the
  distribution’s supported kernel and graphics packages.
- ROCm reports numeric metadata from the default installation when available.
  Other installation prefixes can go undetected. Check the GPU and OS against
  [AMD’s ROCm compatibility matrix](https://rocm.docs.amd.com/en/latest/compatibility/compatibility-matrix.html).
- A [package restart request](https://www.debian.org/doc/debian-policy/ch-opersys.html#signaling-that-a-reboot-is-required)
  appears when the distribution supplies the corresponding marker. No marker
  can establish whether the machine is fully updated.
- On Ubuntu a recent [update-notifier summary](https://sources.debian.org/src/update-notifier/0.99.3debian11/data/update-motd-updates-available)
  can show the count of immediately applicable updates. The parser accepts a
  single recognized English summary, no older than 24 hours and at least as
  recent as the installed package status file. Other formats and package
  managers remain unverified. The date is the cache write time.
- A warning flags less than 5% free swap when swap is configured. Review
  available memory and workload pressure before changing anything. Systems
  without configured swap receive an informational row. The reading uses
  [kernel memory counters](https://man7.org/linux/man-pages/man5/proc_meminfo.5.html).

### Shared limits

On Linux and Windows, a recognized NVIDIA driver can supply its supported
[CUDA driver API version](https://docs.nvidia.com/cuda/cuda-driver-api/cuda_driver_api/group__CUDA__VERSION.html).
AgentMeter tries the version query in fixed system library locations without
calling CUDA initialization. A missing library, failed query or driver
requiring initialization leaves the result unverified. This reading cannot
verify a toolkit installation, runtime compatibility or a successful workload.

On macOS and Linux the open-file check uses AgentMeter’s own
[soft file-descriptor limit](https://man7.org/linux/man-pages/man2/getrlimit.2.html).
A value below 1,024 prompts a check if a build reports open-file errors.
The build process or background service may have a different limit.

An update count belongs to the indicated cache time. A zero count describes
that snapshot only. Recent installs, a deferred update policy or stale
repository information can change what is available. Confirm the current
offer in the OS update settings before taking action.
