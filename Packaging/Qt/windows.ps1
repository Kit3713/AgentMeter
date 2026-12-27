$ErrorActionPreference = 'Stop'
$version = python Packaging/Qt/release_version.py
if ($LASTEXITCODE -or !$version) { throw 'Invalid release label' }
$compiled = & ./build-desktop/Release/agentmeter.exe --version --json | ConvertFrom-Json
if ($LASTEXITCODE -or $compiled.version -ne $version) { throw 'CLI version and release label differ' }
$stage = New-Item -ItemType Directory qt-stage
New-Item -ItemType Directory dist | Out-Null
Copy-Item build-desktop/Release/AgentMeterDesktop.exe,build-desktop/Release/agentmeter.exe $stage
windeployqt --release --no-translations --no-compiler-runtime --no-opengl-sw --no-system-d3d-compiler "$stage/AgentMeterDesktop.exe"
if ($LASTEXITCODE) { throw "windeployqt failed" }
$qt = Split-Path (Split-Path (Get-Command windeployqt.exe).Source)
Copy-Item "$qt/bin/Qt6Concurrent.dll" $stage -Force
foreach ($plugin in 'platforms/qwindows.dll','platforms/qoffscreen.dll') {
    $dir = Split-Path $plugin
    New-Item -ItemType Directory -Force "$stage/$dir" | Out-Null
    Copy-Item "$qt/plugins/$plugin" "$stage/$plugin" -Force
}
# Bundle the app-local x64 redistributable files from the build toolchain.
$vs = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$crt = Get-Item "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" | Sort-Object FullName -Descending | Select-Object -First 1
if (!$crt) { throw "MSVC redist not found" }
Copy-Item "$($crt.FullName)/*.dll" $stage
$dumpbin = Get-Item "$vs/VC/Tools/MSVC/*/bin/Hostx64/x64/dumpbin.exe" | Sort-Object FullName -Descending | Select-Object -First 1
if (!$dumpbin) { throw "MSVC dependency inspector not found" }
$engineFiles = @(python Packaging/Qt/windows-runtime.py qt-stage $dumpbin.FullName)
if ($LASTEXITCODE -or !$engineFiles) { throw "Could not stage the Swift runtime" }
$python = (Get-Command python.exe).Source
python Packaging/Qt/notices.py qt-stage
if ($LASTEXITCODE) { throw "Notices missing" }
& "${env:ProgramFiles(x86)}/Inno Setup 6/ISCC.exe" "/DVersion=$version" Packaging/Qt/setup.iss
if ($LASTEXITCODE) { throw "ISCC failed" }

# Also deliver the headless runner without the GUI, windows plugins or installer.
$headless = New-Item -ItemType Directory 'AgentMeter-CLI'
Copy-Item "$stage/agentmeter.exe","$stage/Qt6Core.dll","$stage/Qt6Network.dll","$stage/LICENSE","$stage/NOTICE.txt" $headless
Copy-Item "$stage/licenses" $headless -Recurse
Copy-Item "$($crt.FullName)/*.dll" $headless
foreach ($name in $engineFiles) { Copy-Item -LiteralPath (Join-Path $stage $name) $headless }
Compress-Archive -Path $headless.FullName -DestinationPath "dist/AgentMeter-$version-Windows-x64-CLI.zip"

# Installation and profile writes belong only on the disposable test runner.
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true') {
    Write-Host 'Packages built. Installed-app checks run on GitHub-hosted Windows only.'
    return
}

# Install the actual EXE in an empty path and run it without the developer kit.
$dest = Join-Path $env:RUNNER_TEMP 'AgentMeter install'
$installer = Get-Item "dist/*Setup.exe"
$process = Start-Process $installer.FullName -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$dest`"" -PassThru -Wait
if ($process.ExitCode) { throw "Installation failed $($process.ExitCode)" }
& $python Packaging/Qt/check_windows_stage.py $stage.FullName $dest
if ($LASTEXITCODE) { throw "Windows QA stage differs from the fresh installation" }
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
$env:QT_PLUGIN_PATH = $null
$env:QT_QPA_PLATFORM_PLUGIN_PATH = $null
$env:QT_QPA_PLATFORM = 'windows'
& $python Packaging/Qt/check-engine.py $dest
if ($LASTEXITCODE) { throw "Installed engine failed" }
& $python Tests/engine.py "$dest/agentmeter.exe"
if ($LASTEXITCODE) { throw "Installed workload failed" }
& $python Tests/packaged_sqlite.py "$dest/agentmeter.exe"
if ($LASTEXITCODE) { throw "Installed SQLite checks failed" }
& $python Tests/fleet_management.py "$dest/agentmeter.exe"
if ($LASTEXITCODE) { throw "Installed fleet checks failed" }
foreach ($test in '--self-test','--ipc-test') {
    $p = Start-Process "$dest/AgentMeterDesktop.exe" -ArgumentList $test -Wait -PassThru
    if ($p.ExitCode) { throw "$test failed $($p.ExitCode)" }
}
$prices = & "$dest/agentmeter.exe" --prices | ConvertFrom-Json
if ($LASTEXITCODE -or $prices.currency -ne 'USD') { throw "Installed CLI failed" }

# In a disposable runner only, exercise the installed command with a spaced path.
if ($env:GITHUB_ACTIONS -eq 'true') {
    $env:CLAUDE_CONFIG_DIR = Join-Path $env:RUNNER_TEMP "Claude test $([guid]::NewGuid())"
    $cli = "$dest/agentmeter.exe"
    $fleet = & $cli report --name testhost --details | ConvertFrom-Json
    if ($LASTEXITCODE -or $fleet.id -ne 'testhost' -or $fleet.platform -ne 'Windows' -or $fleet.models) { throw 'Headless Windows report failed' }
    $state = & $cli --claude-connection connect | ConvertFrom-Json
    if ($LASTEXITCODE -or $state.configuration -ne 'configured') { throw 'Could not connect test profile' }
    $config = Get-Content -LiteralPath "$env:CLAUDE_CONFIG_DIR/settings.json" -Raw | ConvertFrom-Json
    $command = $config.statusLine.command
    $reset = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()+3600
    $json = @{rate_limits=@{seven_day=@{used_percentage=23;resets_at=$reset}}} | ConvertTo-Json -Compress -Depth 4
    $env:PATH += ";$env:SystemRoot\System32\WindowsPowerShell\v1.0"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $json | powershell.exe -NoProfile -NonInteractive -EncodedCommand $encoded
    if ($LASTEXITCODE) { throw 'Status line failed in PowerShell' }
    $state = & $cli --claude-connection status | ConvertFrom-Json
    if ($state.seven_day.remainingPct -ne 77) { throw 'Missing weekly window' }
    $json.Replace('seven_day','five_hour') | & "$env:ProgramFiles/Git/bin/bash.exe" -c $command
    if ($LASTEXITCODE) { throw 'Status line failed in Git Bash' }
    $state = & $cli --claude-connection status | ConvertFrom-Json
    if ($state.five_hour.remainingPct -ne 77 -or $state.seven_day.remainingPct -ne 77) { throw 'Independent windows failed' }
    $state = & $cli --claude-connection disconnect | ConvertFrom-Json
    if ($LASTEXITCODE -or $state.configuration -ne 'off') { throw 'Could not disconnect test profile' }
    # Repeat setup over the existing installation. A private marker proves
    # setup leaves unrelated files alone during an in-place repair.
    $marker = Join-Path $dest 'synthetic-settings.txt'
    Set-Content -LiteralPath $marker -Value 'preserve'
    $process = Start-Process $installer.FullName -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$dest`"" -PassThru -Wait
    if ($process.ExitCode -or (Get-Content -LiteralPath $marker) -ne 'preserve') { throw 'In-place setup failed' }
    $installed = & $cli --version --json | ConvertFrom-Json
    if ($LASTEXITCODE -or $installed.version -ne $version) { throw 'In-place CLI version mismatch' }
}

& $python Packaging/Qt/check-engine.py $headless.FullName
if ($LASTEXITCODE) { throw "Standalone engine failed" }
$report = & "$headless/agentmeter.exe" report --name lab --details | ConvertFrom-Json
if ($LASTEXITCODE -or $report.id -ne 'lab' -or $report.platform -ne 'Windows') { throw 'CLI-only report failed' }
