# Use the clean Setup installation on a disposable hosted runner. These
# checks can exercise Windows Known Folders and must never run locally.
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true') {
    throw 'The Windows installation checks require a disposable GitHub runner.'
}
$dest = Join-Path $env:RUNNER_TEMP 'AgentMeter install'
$installer = Get-Item 'dist/*Setup.exe'
$headless = Get-Item -LiteralPath 'AgentMeter-CLI'
$python = (Get-Command python.exe).Source
$version = & $python Packaging/Qt/release_version.py
if ($LASTEXITCODE -or !$version) { throw 'Invalid release label' }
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

& $python Packaging/Qt/check-engine.py $headless.FullName
if ($LASTEXITCODE) { throw "Standalone engine failed" }
$report = & "$headless/agentmeter.exe" report --name lab --details | ConvertFrom-Json
if ($LASTEXITCODE -or $report.id -ne 'lab' -or $report.platform -ne 'Windows') { throw 'CLI-only report failed' }
