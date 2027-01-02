#requires -Version 7.3
# Build only. No signing, package installation, widget pinning or policy changes.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$CliDirectory,
    [string]$Publisher = 'CN=AgentMeter contributors'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Use an x64 Windows SDK build host with .NET 10, clang and Python 3.10 or newer.'
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
if (!$CliDirectory) { $CliDirectory = Join-Path $repo 'AgentMeter-CLI' }
$cli = (Resolve-Path -LiteralPath $CliDirectory).Path
$version = & python -B (Join-Path $repo 'Packaging/Qt/release_version.py')
if ($LASTEXITCODE -or $version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { throw 'Invalid release label.' }
$kitsRoot = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots').KitsRoot10
$pack = Get-ChildItem -Path "$kitsRoot\bin\10.*\x64\makeappx.exe" |
    Sort-Object { [version]$_.Directory.Parent.Name } -Descending | Select-Object -First 1
if (!$pack) { throw 'The Windows SDK MakeAppx utility is required.' }
if (!(Test-Path -LiteralPath $OutputDirectory)) { New-Item -ItemType Directory -Path $OutputDirectory | Out-Null }
$output = (Resolve-Path -LiteralPath $OutputDirectory).Path
$msix = Join-Path $output "AgentMeter-Widgets-$version-x64.msix"
if ((Test-Path -LiteralPath $msix) -or (Test-Path -LiteralPath "$msix.sha256")) {
    throw 'Choose a new output directory. Existing packages are preserved.'
}
$scratch = [IO.Directory]::CreateTempSubdirectory('AgentMeter-Board-').FullName
$build = Join-Path $scratch 'build'
$stage = Join-Path $scratch 'package'
$probe = Join-Path $scratch 'probe'
$previousTelemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'

function Invoke-WidgetDotNet {
    & dotnet @args
    if ($LASTEXITCODE) { throw 'Windows widget compilation or assertions failed.' }
}

Push-Location $PSScriptRoot
try {
    & python -B Tests/check_package.py
    if ($LASTEXITCODE) { throw 'The extension declaration does not match the server.' }
    $native = Join-Path $scratch 'AgentMeterQuotaMark.dll'
    & clang -std=c11 -O2 -Wall -Wextra -Werror -shared (Join-Path $repo 'SharedCore/QuotaMark.c') -o $native -Xlinker '/EXPORT:am_quota_mark'
    if ($LASTEXITCODE) { throw 'The shared quota renderer did not build.' }
    # Keep switches containing a colon intact when forwarded through @args.
    Invoke-WidgetDotNet build Tests/AgentMeter.Widgets.Tests.csproj -c Release --artifacts-path $build '-m:2'
    $testDir = Join-Path $build 'bin/AgentMeter.Widgets.Tests/release'
    Copy-Item -LiteralPath $native -Destination $testDir
    Invoke-WidgetDotNet (Join-Path $testDir 'AgentMeter.Widgets.Tests.dll')

    Invoke-WidgetDotNet publish AgentMeter.Widgets.csproj -c Release -r win-x64 --artifacts-path $build -o $stage '-m:2' "-p:Version=$version"
    Invoke-WidgetDotNet publish Tests/Activation/AgentMeter.Widgets.Activation.csproj -c Release -r win-x64 --artifacts-path $build -o $probe '-m:2' "-p:Version=$version"
    foreach ($folder in $stage,$probe) {
        Copy-Item -LiteralPath $native -Destination $folder
        & (Join-Path $PSScriptRoot '../PowerToys/Copy-Cli.ps1') -CliDirectory $cli -Destination (Join-Path $folder 'AgentMeter-CLI')
    }
    # Register a randomly named, process-lifetime COM test class only. This
    # console test owns a marked synthetic CLI profile. No Board UI opens.
    & (Join-Path $probe 'AgentMeter.Widgets.Activation.exe')
    if ($LASTEXITCODE) { throw 'Widget activation or isolated CLI checks failed.' }

    $assets = (New-Item -ItemType Directory -Path (Join-Path $stage 'Assets')).FullName
    Get-ChildItem -LiteralPath Assets -File -Filter '*.png' | Copy-Item -Destination $assets
    $public = (New-Item -ItemType Directory -Path (Join-Path $stage 'Public')).FullName
    Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $public
    $notices = (New-Item -ItemType Directory -Path (Join-Path $stage 'Notices')).FullName
    $project = Get-Content (Join-Path $build 'obj/AgentMeter.Widgets/project.assets.json') -Raw | ConvertFrom-Json
    $packages = @($project.packageFolders.PSObject.Properties.Name)[0]
    $config = Get-Content (Join-Path $stage 'AgentMeter.Widgets.runtimeconfig.json') -Raw | ConvertFrom-Json
    $runtime = ($config.runtimeOptions.includedFrameworks | Where-Object name -eq 'Microsoft.NETCore.App').version
    foreach ($name in 'LICENSE.TXT','THIRD-PARTY-NOTICES.TXT') {
        Copy-Item -LiteralPath (Join-Path $packages "microsoft.netcore.app.runtime.win-x64/$runtime/$name") -Destination $notices
    }
    foreach ($part in 'base','widgets') {
        Copy-Item -LiteralPath (Join-Path $packages "microsoft.windowsappsdk.$part/2.7.2/license.txt") -Destination (Join-Path $notices "AppSDK-$part.txt")
    }
    [xml]$manifest = Get-Content AppxManifest.xml -Raw
    $manifest.Package.Identity.Publisher = $Publisher
    $manifest.Package.Identity.Version = $version.Split('-')[0] + '.0'
    $manifest.Save((Join-Path $stage 'AppxManifest.xml'))
    & python -B Tests/check_package.py $stage
    if ($LASTEXITCODE) { throw 'Missing staged component.' }
    $candidate = Join-Path $scratch 'candidate.msix'
    & $pack.FullName pack /d $stage /p $candidate /h SHA256
    if ($LASTEXITCODE) { throw 'MakeAppx validation failed.' }
    $expanded = Join-Path $scratch 'unpacked'
    & $pack.FullName unpack /p $candidate /d $expanded
    if ($LASTEXITCODE) { throw 'Cannot reopen the generated MSIX.' }
    & python -B Tests/check_package.py $expanded
    if ($LASTEXITCODE) { throw 'MSIX identity or contents changed.' }
    foreach ($file in Get-ChildItem -LiteralPath $stage -File -Recurse) {
        $relative = [IO.Path]::GetRelativePath($stage, $file.FullName)
        $packedFile = Join-Path $expanded $relative
        if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $packedFile).Hash) {
            throw "MSIX payload differs at $relative"
        }
    }
    Copy-Item -LiteralPath $candidate -Destination $msix
    $hash = (Get-FileHash -LiteralPath $msix -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$msix.sha256", "$hash  $([IO.Path]::GetFileName($msix))" + [Environment]::NewLine)
    Write-Host "Verified unsigned widget package $msix"
}
finally {
    Pop-Location
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $previousTelemetry
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
