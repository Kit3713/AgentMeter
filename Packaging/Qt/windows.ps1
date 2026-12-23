$ErrorActionPreference = 'Stop'
$version = python -c "import plistlib;print(plistlib.load(open('Info.plist','rb'))['CFBundleShortVersionString'])"
$stage = New-Item -ItemType Directory qt-stage
New-Item -ItemType Directory dist | Out-Null
Copy-Item build-desktop/Release/AgentMeterDesktop.exe,build-desktop/Release/agentmeter.exe $stage
windeployqt --release --no-translations --no-compiler-runtime --no-opengl-sw --no-system-d3d-compiler "$stage/AgentMeterDesktop.exe"
if ($LASTEXITCODE) { throw "windeployqt failed" }
$qt = Split-Path (Split-Path (Get-Command windeployqt.exe).Source)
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
