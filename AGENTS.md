# AgentMeter engineering requirements

## Fleet parity

Every AgentMeter tool is a Fleet tool. Apply this rule to existing features, new features, changes to measurement semantics and changes to the interfaces.

- Design each feature for this computer and a selected managed machine, including headless reporters. Use the same Swift computation, units, filters, evidence, coverage and missing-value behavior on both. Make the feature discoverable in the desktop clients and CLI.
- Make the host, source, observation age and scope visible. Keep cached historical results usable when allowed. An offline host cannot contribute stale measurements to live totals.
- Use the existing permissioned Fleet transport. Keep observation separate from action. Use scoped grants for sensitive detail, previews and recorded outcomes for changes, and recovery for settings. Never forward arbitrary commands, credentials, prompts or personal paths.
- For a capability requiring a specific OS, hardware, local identity or on-device consent, surface that requirement on the controller. Implement all supported steps remotely. A missing adapter or incomplete UI is work remaining.
- Test the local and managed paths together, including older reporters, authorization failure, revocation, stale data and headless operation. Include the results and any remaining platform limits in the release evidence.

Keep the native SwiftUI and open-source Qt clients thin. Preserve archive and mobile compatibility, prefer bounded incremental collection, and use synthetic fixtures for public tests and screenshots.
