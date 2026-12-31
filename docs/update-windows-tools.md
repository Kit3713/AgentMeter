# Windows tool versions and reviewed updates

Update Center checks the selected machine's installation metadata. A
Windows reporter can show an installed version even when it cannot safely
start an update. Identifying a product and checking for a publisher release
are separate operations.

## How versions are identified

- **Windows packages.** Codex Desktop, ChatGPT and Claude Desktop use
  fixed package families including the publisher ID. The reader checks the
  [current user's registration](https://learn.microsoft.com/en-us/windows/win32/api/appmodel/nf-appmodel-getpackagesbypackagefamily)
  and the main [package identity](https://learn.microsoft.com/en-us/windows/win32/api/appmodel/nf-appmodel-packageidfromfullname).
  Resource packages are skipped. Multiple main copies leave that version
  unresolved. A version check does not inspect privacy declarations.
- **Desktop apps and CLIs.** The reader checks fixed filenames under
  Windows known folders. It can match the
  [product name and version resource](https://learn.microsoft.com/en-us/windows/win32/api/winver/nf-winver-verqueryvaluew)
  or a known installer key with matching title and publisher alongside
  the expected executable. Supported locations include the current user's
  standard programs directory, Program Files, and the documented
  [Grok](https://x.ai/cli/install.ps1) and
  [Antigravity CLI](https://antigravity.google/docs/getting-started/?app=antigravity&tab=cli)
  installation folders. The checks distinguish the Antigravity app, IDE
  and CLI. They cover Gemini Desktop, Cursor, Windsurf, Zed, Visual Studio
  Code, Ollama and LM Studio where matching records are available.
- **JavaScript packages.** The [allowlist](../src/Engine/DeveloperTools.swift)
  checks the package name, numeric release, declared command and corresponding
  regular file. It covers current and selected older Claude Code, Codex,
  Gemini CLI, OpenCode and GitHub Copilot CLI layouts. A numeric build
  suffix such as `1.2.3+417` normalizes to `1.2.3`. A prerelease label
  cannot establish a stable installed release.

The [standalone CLI check](../src/Engine/WindowsToolInventory.swift)
can also recognize a console executable in a supported per-user Grok or
Antigravity CLI location. A matching header alone establishes presence
with **Version unknown**. For a unified Grok install, the reader compares
the switch receipt, source and active copy using file lengths, Windows
modification times and the first 4 KiB of the two files. A staged
`agent-host.version` alone cannot establish the active Grok version.
Conflicting standalone and registered Grok versions are left unresolved.
These checks supply inventory evidence only. A standalone copy cannot
authorize a WinGet request.

The reader does not run tools, evaluate commands from the registry, search
the shell path or crawl installation trees. Reparse points, network paths,
offline files and oversized records are skipped. Product metadata is
installation evidence. It cannot attest to a binary's publisher signature.
Moving a tool, using a custom package root or installing a binary without
recognizable version metadata can leave its version unknown.

## Which updates can start

Only the following current-user **portable** WinGet registrations are
eligible. These IDs select CLI products, independently of desktop apps
with similar names. Microsoft publishes the installer types in the
[Windows Package Manager catalog](https://github.com/microsoft/winget-pkgs).

| Tool | Exact WinGet package |
| --- | --- |
| Antigravity CLI | [Google.AntigravityCLI](https://github.com/microsoft/winget-pkgs/tree/master/manifests/g/Google/AntigravityCLI) |
| Grok CLI | [xAI.GrokBuild](https://github.com/microsoft/winget-pkgs/tree/master/manifests/x/xAI/GrokBuild) |
| Claude Code | [Anthropic.ClaudeCode](https://github.com/microsoft/winget-pkgs/tree/master/manifests/a/Anthropic/ClaudeCode) |
| Codex CLI | [OpenAI.Codex](https://github.com/microsoft/winget-pkgs/tree/master/manifests/o/OpenAI/Codex) |
| GitHub Copilot CLI | [GitHub.Copilot](https://github.com/microsoft/winget-pkgs/tree/master/manifests/g/GitHub/Copilot) |

The reporter checks the current user's
[portable registration](https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerCommonCore/PortableARPEntry.cpp),
including the exact package and source identifiers, portable installer type,
publisher, product, installed release and standard local package directory.
The expected executable must exist there. The launcher must come from the
registered Microsoft Desktop App Installer package in the protected
WindowsApps directory, with [Store or inbox origin](https://learn.microsoft.com/en-us/windows/win32/api/appmodel/nf-appmodel-getstagedpackageorigin).
Elevated and impersonating callers are ineligible. An
[enabled Administrators group](https://learn.microsoft.com/en-us/windows/win32/api/securitybaseapi/nf-securitybaseapi-checktokenmembership)
also disqualifies the caller. The reporter builds a fresh environment from
the Windows, Program Files, profile and application-data directories. Its
search path contains only System32. No inherited shell configuration,
proxy credentials or access tokens are included.

After explicit review, the reporter runs a local
[source export](https://learn.microsoft.com/en-us/windows/package-manager/winget/source)
for the named catalog, limited to five seconds and 8 KiB. The source
identifier, endpoint, type, trust flags and package identities must match
[Microsoft's defaults](https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerRepositoryCore/SourceList.cpp).
The reporter rechecks the launcher and the reviewed installed version
before starting an [exact WinGet upgrade](https://learn.microsoft.com/en-us/windows/package-manager/winget/upgrade).
Only a single user-scoped portable package is requested. Dependency
installation is skipped. Authentication and installation are silent.
AgentMeter passes no custom installer arguments, force options, license
acceptance, hash exceptions, reboot or browser instructions.

A nonzero exit observed during the first 250 milliseconds is reported as a
failed start. A launch receipt otherwise records only that the command started. WinGet decides which
eligible newer release is available and may decline it. Recheck the
installed version to confirm the result. A different installer type, a
changed installation, missing permissions, a renamed source or required
interaction can prevent an update. Use the publisher's instructions when
the reviewed path is unavailable.

## Verification

[Inventory fixtures](../Tests/Portable/WindowsToolInventoryTests.swift)
exercise exact commands, alternate layouts, invalid versions and redirected
metadata. [Upgrade fixtures](../Tests/Portable/WindowsToolUpgradeTests.swift)
exercise the five fixed commands, substituted catalogs and changed
installations, plus the fixed directory-only environment.
[Fleet tests](../Tests/Portable/FleetToolUpgradeTests.swift)
exercise scoped review and application with a synthetic updater. These
checks do not install software or start an update.
