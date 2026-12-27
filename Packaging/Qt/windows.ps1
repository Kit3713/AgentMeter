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

# Verify the installed bytes before any profile-dependent commands run.
$dest = Join-Path $env:RUNNER_TEMP 'AgentMeter install'
$installer = Get-Item "dist/*Setup.exe"
$process = Start-Process $installer.FullName -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$dest`"" -PassThru -Wait
if ($process.ExitCode) { throw "Installation failed $($process.ExitCode)" }
& $python Packaging/Qt/check_windows_stage.py $stage.FullName $dest
if ($LASTEXITCODE) { throw "Windows QA stage differs from the fresh installation" }
