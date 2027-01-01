# Contributing to AgentMeter

[@Kit3713](https://github.com/Kit3713) and [@abc3-Mac](https://github.com/abc3-Mac) maintain AgentMeter. Both review changes throughout the project. Contributions are welcome, especially from people with different agent setups, local models and operating systems. You can help by reproducing a measurement, improving a confusing label, documenting a provider format or sending a patch.

## Start with a question

For a small first patch, browse [good first issues](https://github.com/Kit3713/AgentMeter/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22). Each includes a suggested starting file and a way to check the change. The [wiki](https://github.com/Kit3713/AgentMeter/wiki) shows how people use these features.

[Discussions](https://github.com/Kit3713/AgentMeter/discussions) is open for questions, early ideas and comparing notes. Read our [community guidelines](CODE_OF_CONDUCT.md) and [private reporting guide](SECURITY.md).

- [Report an incorrect reading or a bug](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md). Include the version, sampling interval, expected value and how you measured it.
- [Propose a feature or integration](https://github.com/Kit3713/AgentMeter/issues/new?template=idea.md). Explain the decision you want the dashboard or CLI to help you make.
- For large changes, open an issue first so we can agree on a small testable scope. Small fixes can go straight to a pull request.

Keep examples synthetic. Public issues, screenshots and logs can reveal project names, prompts, account details and process names. Never attach raw transcripts, app databases, private snapshots, credentials or customer information. If you find a sensitive issue, contact the maintainer privately before posting details.

## Reproduce a reading

Pick a quantity from the [measurement audit](docs/measurement-audit.md). Write a small example that checks the arithmetic independently, including its units, missing evidence and one boundary case. For example, 1,000 bytes observed over 10 seconds gives 100 bytes per second. A 50-second gap should reduce coverage. Test the same example in a selected machine report and keep stale samples out of live totals. The [cross-platform ledger](Tests/measurement-parity.md) shows how.

## Build and test

For Windows and Linux dashboard work, start with the [C++/Qt build guide](Desktop/README.md#build-and-launch). The Qt entry point is [Desktop/main.cpp](Desktop/main.cpp), the CLI is [Desktop/cli.cpp](Desktop/cli.cpp), and [SharedCore](SharedCore) contains shared measurement logic. Use the matching compiler kit for Qt 6.8 or newer and run the CTest suite. Do not commit generated installers or build directories.

On a Mac with a recent Swift toolchain and the macOS SDK, run these from the repository root.

```sh
bash test.sh
swift test
bash build.sh
```

The Mac build produces AgentMeter.app. To test the installer locally, run `bash Packaging/release.sh`. This builds an ad hoc app and unsigned installer for inspection. Production signing is separate and uses Developer ID credentials in the maintainer’s keychain. No signing keys are needed for contributions.

On Linux, install Swift and the SQLite development headers, then run `swift test` and `swift run agentmeter report --name demo`. Tests use synthetic events or local process counters. No provider login is required.

## Fleet coverage

Build each tool for this computer and for an explicitly selected managed machine. Follow the [project requirements](AGENTS.md) and [Fleet coverage guide](docs/fleet-coverage.md). Add the typed report or permissioned action to the controller, preserve units and missing values, and test both paths with the same synthetic input. Explain device-specific requirements in the controller. Run `python3 -B Tests/fleet_coverage.py CLI` against the built executable alongside the Swift and desktop tests.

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
- **Optional Mac private review identity.** Session keys work without a profile. For the persistent option, supply `AGENTMETER_REVIEW_PROFILE` as an absolute path to an Apple Developer ID distribution profile for the exact `io.github.kit3713.AgentMeter` app ID and signing certificate. The [packaging validator](Packaging/mac_review_profile.py) stages only the app and team ID entitlements in the signed distribution app. The CLI receives no Keychain entitlement. Keep the profile out of Git and review its distribution metadata, including public certificates, because the selected profile ships inside the bundle. See [Apple’s distribution guidance](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac) and [profile format caveats](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles). This is independent of Endpoint Security. Before publishing a provisioned build, verify persistent enrollment and user presence on a test Mac, including a fresh launch and cancellation. Never post profiles, certificates or prompts to an issue.
- `bash Packaging/notarize.sh --release` runs tests, signs, submits, staples and verifies the app and installer. Publish only after both checks succeed. See [Apple’s notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).


### Windows and Linux packaging

The reviewed Swift 6.4.3 and 6.4.4 kits use [unmodified license texts](Packaging/Qt/swift-licenses) from their verified package builds. The [packaging script](Packaging/Qt/swift_notices.py) pins each SHA-256 digest and includes the corresponding upstream URLs in the installed manifest. For another toolchain version, review the license sources and ICU version before adding it to the offline list. Keep the original whitespace and line endings. Any missing or changed pinned notice stops the build.

The [desktop workflow](.github/workflows/check.yml) installs Windows Setup on a disposable runner and runs the Linux AppImage under a virtual display. It tests the shared Swift engine, Antigravity SQLite import, dashboards, IPC, upgrades and standalone CLIs. Record hardware-only checks separately.

On macOS and Ubuntu the workflow also runs [the local Fleet rehearsal](Tests/fleet_pair.py) twice, alternating the native and Qt CLIs as controller. Both processes use disposable profiles. The fixture checks local permissions, previews, recovery and revocation, then exchanges synthetic reports to check duplicate routes and sparse history. It opens no SSH connection. Live synchronization and server access controls require separate verification.

On pushes to this repository, the hosted Linux job also exercises the packaged controller and reporter through [restricted OpenSSH commands](Tests/fleet_ssh.py). It runs in a disposable container with only a loopback interface. The accounts, keys and fixture archives disappear with the container. The test covers reporting, role checks, approval, recovery, history synchronization and revocation. Never use an existing account or key for this fixture.

The Windows job also retains `AgentMeter-Windows-QA` for two days. It contains the application files compared byte for byte with a fresh installation, without Setup or an uninstaller. Keep this test artifact out of the release folder. Extract it separately and use a disposable test profile for side-by-side checks. Launching the executable normally still uses the current user’s settings.

For a release, use the successful workflow run for the exact reviewed commit. Check out that commit when generating checksums so the [release label](Packaging/Qt/release_version.py) matches the downloads. Assemble a clean staging directory with seven files.

- From `AgentMeter-Windows-x64`, take the Setup EXE and standalone CLI ZIP.
- From `AgentMeter-Linux-x64`, take the AppImage, standalone CLI tarball and matching Qt Base source archive.
- From the verified Mac build, take the notarized arm64 installer and app ZIP. Leave the Mac-only checksum file in its original output directory.

Build the eighth asset from that commit. It contains the Claude Code and Codex plugins. Create the complete manifest once, then verify it again against the staged files.

```sh
python3 Packaging/plugins.py path/to/release
python3 Packaging/Qt/release_manifest.py path/to/release --write
python3 Packaging/Qt/release_manifest.py path/to/release
```

The [offline check](Packaging/Qt/release_manifest.py) verifies all eight filenames, hashes the downloads and checks the Qt archive against its pinned digest. It refuses to overwrite an existing manifest. Keep `SHA256SUMS` with all eight assets because remote installation uses the standalone archives. Follow the signing checks above and verify the public asset digests and links after publication. Document the tested environments, supported architectures and signing status in the release notes.

If an AppImage tool digest changes, review the upstream release before updating the pinned SHA-256 values in [linux.sh](Packaging/Qt/linux.sh).
