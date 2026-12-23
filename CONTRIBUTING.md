# Contributing to AgentMeter

[@Kit3713](https://github.com/Kit3713) and [@abc3-Mac](https://github.com/abc3-Mac) maintain AgentMeter. Both review changes throughout the project. Contributions are welcome, especially from people with different agent setups, local models and operating systems. You can help by reproducing a measurement, improving a confusing label, documenting a provider format or sending a patch.

## Start with a question

[Discussions](https://github.com/Kit3713/AgentMeter/discussions) is open for questions, early ideas and comparing notes. Read our [community guidelines](CODE_OF_CONDUCT.md) and [private reporting guide](SECURITY.md).

- [Report an incorrect reading or a bug](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md). Include the version, sampling interval, expected value and how you measured it.
- [Propose a feature or integration](https://github.com/Kit3713/AgentMeter/issues/new?template=idea.md). Explain the decision you want the dashboard or CLI to help you make.
- For large changes, open an issue first so we can agree on a small testable scope. Small fixes can go straight to a pull request.

Keep examples synthetic. Public issues, screenshots and logs can reveal project names, prompts, account details and process names. Never attach raw transcripts, app databases, private snapshots, credentials or customer information. If you find a sensitive issue, contact the maintainer privately before posting details.

## Build and test

On a Mac with a recent Swift toolchain and the macOS SDK, run these from the repository root.

```sh
bash test.sh
swift test
bash build.sh
```

The Mac build produces AgentMeter.app. To test the installer locally, run `bash Packaging/release.sh`. This builds an ad hoc app and unsigned installer for inspection. Production signing is separate and uses Developer ID credentials in the maintainer’s keychain. No signing keys are needed for contributions.

On Linux, install Swift and the SQLite development headers, then run `swift test` and `swift run agentmeter report --name demo`. Tests use synthetic events or local process counters. No provider login is required.

## What helps a patch get reviewed

1. Keep unrelated formatting and refactors separate. Explain the problem and the user-visible change.
2. Add a failing synthetic example when fixing a parser, unit conversion or attribution error. Include missing counters and duplicate events where relevant.
3. Keep the GUI and CLI consistent. Describe sampling windows, denominators and which fields can be missing. A running model server alone says nothing about token generation.
4. For collector changes, measure idle cost and disk writes before and after with the same refresh interval. Avoid network calls in ordinary queries.
5. For new platforms, keep OS-specific counters behind a sampler. Test against the shared fixtures under Tests/Portable. Explain differences in memory and disk accounting.

The project is MIT licensed. By submitting code, you agree that your contribution can be distributed under the project's license. Provider logos retain their original licenses.

## Maintainer release checks

Use a Mac with a full Xcode installation selected. Review pending agreements at [Apple Developer](https://developer.apple.com/account/). Make sure the login keychain has a Developer ID Application identity and a matching Developer ID Installer identity with their private keys. No secrets belong in the project.

- `bash Packaging/notarize.sh --check` checks tools, signing identities and a local notary profile. The last step contacts Apple without uploading software.
- `bash Packaging/notarize.sh --setup` uses Apple’s interactive prompts to store the AgentMeter profile in Keychain. Use an app-specific password or an App Store Connect key locally. Never send credentials in chat or commit them. To reuse a different profile set NOTARY_PROFILE to its name.
- `bash Packaging/notarize.sh --release` runs tests, signs, submits, staples and verifies the app and installer. Publish only after both checks succeed. See [Apple’s notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
