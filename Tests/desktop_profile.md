# Isolated Qt desktop checks

Use a **new disposable directory** and a build containing the profile guard. This is a test of the Qt dashboard, its console companion and their local socket. Leave any existing installation running. Never set the override permanently or point it at a real home, account or existing AgentMeter store.

## Automated offscreen check

After building both Qt executables, run the following command from the repository root.

```sh
ctest --test-dir build-desktop -C Release -R '^isolated-desktop$' --output-on-failure
```

If Python was unavailable at CMake configuration time, run `python3 Tests/desktop_profile.py DESKTOP_EXECUTABLE CLI_EXECUTABLE` with paths to the same build. On macOS supply the executable inside `AgentMeterDesktop.app/Contents/MacOS`. The test requires the Qt offscreen platform plugin and permission to open local sockets. It does not use SSH or a network server.

The script creates two temporary profiles with distinct synthetic totals. It checks rejected overrides, the eight sections and sixteen views at narrow and wide sizes, keyboard shortcuts, scroll behavior, the floating widget, separate settings, live console queries and actual second-process window restoration. It also changes a heading and the selector width in one event to verify that exactly one tab bar or picker appears. The first process uses `--test-dashboard` to drive the offscreen exercise. This flag requires an isolated profile and the offscreen plugin. The second process launches without flags.

On Windows the script points Qt's offscreen FreeType reader at the installed Windows fonts for its child processes only. No fonts are installed or copied. The exercise checks for distinct Latin glyphs before measuring the toolbar. Every multi-view page must show exactly one selector. At a window width of 1,360 logical pixels, every tab must fit, including the Quotas page with its extra connection button. Failure reports include tab and picker visibility, available width, tab width and font availability as numbers.

## Windows tray check

Use a PowerShell session in the directory containing the **test build**. The following example creates an empty marker and passes the override to each child process individually. The disposable directory must be on a fixed local drive. Its access list can include the current user, local administrators and SYSTEM. A missing or invalid marker, link, junction or shared profile causes startup to fail. Use a fresh private folder if startup fails. Leave the access rights on your existing folders unchanged.

```powershell
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("AgentMeter-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $testRoot -ErrorAction Stop | Out-Null
New-Item -ItemType File -Path (Join-Path $testRoot ".agentmeter-test") -ErrorAction Stop | Out-Null
$launch = [Diagnostics.ProcessStartInfo]::new()
$launch.UseShellExecute = $false
$launch.EnvironmentVariables["AGENTMETER_TEST_HOME"] = $testRoot
$launch.FileName = (Resolve-Path ".\agentmeter.exe").Path
$launch.Arguments = "index status --json"
$launch.RedirectStandardOutput = $true
$check = [Diagnostics.Process]::Start($launch)
$status = $check.StandardOutput.ReadToEnd() | ConvertFrom-Json
$check.WaitForExit()
if ($check.ExitCode -ne 0 -or $status.testProfile -ne $true) {
    throw "This CLI did not confirm an isolated profile."
}
$launch.FileName = (Resolve-Path ".\AgentMeterDesktop.exe").Path
$launch.Arguments = ""
$launch.RedirectStandardOutput = $false
$dashboard = [Diagnostics.Process]::Start($launch)
```

1. Confirm the **Test profile** window label and the gold **T** tray icon. If either is absent, stop the check. The normal dashboard and its tray icon should remain unchanged.
2. Use Ctrl+1 through Ctrl+8 to visit Activity, Usage, Performance, Storage, Local AI, Fleet, Diagnostics and Security & Privacy. Ctrl+Shift+[ and Ctrl+Shift+] move between views in the current section. Ctrl+Shift+1 through Ctrl+Shift+6 open Analytics, Execution tree, Incidents, Model lab, Costs and Management directly. Check that Ctrl+8 opens Fleet and Ctrl+9 opens Analytics. Resize the window, scroll to the bottom and change views. Each view should open at the top. Check the tabs and their compact selector.
3. Toggle the widget and check its test label. Close the test dashboard to the tray. Reopen it using the gold T. Close it to the tray again.
4. In the same PowerShell session run `$second = [Diagnostics.Process]::Start($launch)`. The existing test window should return. The second process should exit. Check `$second.HasExited` and `$dashboard.HasExited` for true and false respectively.
5. Use **Quit test profile** on the gold T menu. Verify the original personal dashboard is still running. Discard only the temporary profile after the test exits.

## What the profile isolates

`AGENTMETER_TEST_HOME` must be an absolute directory containing an empty regular `.agentmeter-test` file. On Unix use an owner-only directory such as one created by `mktemp -d`. Only add synthetic logs. The fixture reads supported folders beneath that directory, including `local`, `.codex/sessions` and `.claude/projects`. The shared archive lives in `data`. Dashboard preferences, lock and fallback summary live under `data/qt`. The socket name is distinct from the personal dashboard and other test profiles.

The GUI uses real OS process and device counters. A test snapshot can include process IDs, provider families and resource measurements. Keep the profile and its output private. Personal configuration, file pickers, external provider checks, Fleet polling, discovery, publishing and management actions are disabled in the test GUI. The console retains offline fixture commands such as account scans, quota receipts and local-only Fleet policy tests. Offscreen success does not establish native Windows tray behavior.
