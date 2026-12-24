$ErrorActionPreference = 'Stop'
$version = python -c "import plistlib;print(plistlib.load(open('Info.plist','rb'))['CFBundleShortVersionString'])"
$stage = New-Item -ItemType Directory qt-stage
New-Item -ItemType Directory dist | Out-Null
Copy-Item build-desktop/Release/AgentMeterDesktop.exe,build-desktop/Release/agentmeter.exe $stage
windeployqt --release --no-translations --no-compiler-runtime --no-opengl-sw --no-system-d3d-compiler "$stage/AgentMeterDesktop.exe"
if ($LASTEXITCODE) { throw "windeployqt failed" }
$qt = Split-Path (Split-Path (Get-Command windeployqt.exe).Source)
Copy-Item "$qt/bin/Qt6Concurrent.dll" $stage -Force
foreach ($plugin in 'platforms/qwindows.dll','platforms/qoffscreen.dll','sqldrivers/qsqlite.dll') {
    $dir = Split-Path $plugin
    New-Item -ItemType Directory -Force "$stage/$dir" | Out-Null
    Copy-Item "$qt/plugins/$plugin" "$stage/$plugin" -Force
}
# Bundle the app-local x64 redistributable files from the build toolchain.
$vs = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$crt = Get-Item "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" | Sort-Object FullName -Descending | Select-Object -First 1
if (!$crt) { throw "MSVC redist not found" }
Copy-Item "$($crt.FullName)/*.dll" $stage
python Packaging/Qt/notices.py qt-stage
if ($LASTEXITCODE) { throw "Notices missing" }
& "${env:ProgramFiles(x86)}/Inno Setup 6/ISCC.exe" "/DVersion=$version" Packaging/Qt/setup.iss
if ($LASTEXITCODE) { throw "ISCC failed" }
# Install the actual EXE in an empty path and run it without the developer kit.
$dest = Join-Path $env:RUNNER_TEMP 'AgentMeter install'
$installer = Get-Item "dist/*Setup.exe"
$process = Start-Process $installer.FullName -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$dest`"" -PassThru -Wait
if ($process.ExitCode) { throw "Installation failed $($process.ExitCode)" }
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
$env:QT_PLUGIN_PATH = $null
$env:QT_QPA_PLATFORM_PLUGIN_PATH = $null
$env:QT_QPA_PLATFORM = 'windows'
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
    if ($state.configuration -ne 'off') { throw 'Could not disconnect test profile' }
}

# Also deliver the headless runner without the GUI, windows plugins or installer.
$headless = New-Item -ItemType Directory 'AgentMeter-CLI'
Copy-Item "$stage/agentmeter.exe","$stage/Qt6Core.dll","$stage/Qt6Concurrent.dll","$stage/Qt6Network.dll","$stage/Qt6Sql.dll","$stage/LICENSE","$stage/NOTICE.txt" $headless
Copy-Item "$stage/licenses","$stage/sqldrivers" $headless -Recurse
Copy-Item "$($crt.FullName)/*.dll" $headless
$report = & "$headless/agentmeter.exe" report --name lab --details | ConvertFrom-Json
if ($LASTEXITCODE -or $report.id -ne 'lab' -or $report.platform -ne 'Windows') { throw 'CLI-only report failed' }
Compress-Archive -Path $headless.FullName -DestinationPath "dist/AgentMeter-$version-Windows-x64-CLI.zip"
