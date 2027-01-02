# This builds and verifies an unsigned MSIX. No registration, signing, launch
# of any installed app, network refresh or certificate changes.
#requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$CliDirectory,
    [string]$Publisher = 'CN=AgentMeter contributors'
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Use x64 Windows with the Windows SDK, LLVM and .NET 10.'
}
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
if (!$CliDirectory) { $CliDirectory = Join-Path $root 'AgentMeter-CLI' }
$source = (Resolve-Path -LiteralPath $CliDirectory).Path
$version = & python (Join-Path $root 'Packaging/Qt/release_version.py')
if ($LASTEXITCODE -or $version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { throw 'Invalid release version.' }
$numeric = $version.Split('-')[0]
$kits = Join-Path (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots').KitsRoot10 'bin'
$pack = Get-ChildItem -Path "$kits\10.*\x64\makeappx.exe" |
    Sort-Object { [version]$_.Directory.Parent.Name } -Descending | Select-Object -First 1
if (!$pack) { throw 'Install a current Windows 10 or 11 SDK with MakeAppx.' }
if (!(Test-Path -LiteralPath $OutputDirectory)) {
    New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
}
$output = (Resolve-Path -LiteralPath $OutputDirectory).Path
$artifact = Join-Path $output "AgentMeter-PowerToys-$version-x64.msix"
if ((Test-Path -LiteralPath $artifact) -or (Test-Path -LiteralPath "$artifact.sha256")) {
    throw 'Use a fresh output location to preserve previous packages.'
}
$temp = [IO.Directory]::CreateTempSubdirectory('AgentMeter-Dock-').FullName
$artifacts = Join-Path $temp 'build'
$stage = Join-Path $temp 'package'
$hostTest = Join-Path $temp 'host'
$oldTelemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'

function Invoke-Dotnet {
    & dotnet @args
    if ($LASTEXITCODE) { throw 'PowerToys build or synthetic check failed.' }
}

Push-Location $PSScriptRoot
try {
    # Keep switches containing a colon intact when forwarded through @args.
    Invoke-Dotnet build Tests/Protocol.csproj -c Release --artifacts-path $artifacts '-m:2'
    Invoke-Dotnet (Join-Path $artifacts 'bin/Protocol/release/Protocol.dll')
    Invoke-Dotnet publish AgentMeter.PowerToys.csproj -c Release -r win-x64 --artifacts-path $artifacts -o $stage '-m:2' "-p:Version=$version"
    Invoke-Dotnet publish Tests/HostTests.csproj -c Release -r win-x64 --artifacts-path $artifacts -o $hostTest '-m:2' "-p:Version=$version"

    $native = Join-Path $temp 'AgentMeterQuota.dll'
    & clang -std=c11 -O2 -Wall -Wextra -Werror -shared (Join-Path $root 'SharedCore/QuotaMark.c') -o $native -Xlinker '/EXPORT:am_quota_mark'
    if ($LASTEXITCODE) { throw 'Could not build shared provider artwork.' }
    foreach ($folder in $stage,$hostTest) {
        Copy-Item -LiteralPath $native -Destination $folder
        & "$PSScriptRoot/Copy-Cli.ps1" -CliDirectory $source -Destination (Join-Path $folder 'AgentMeter-CLI')
        $assets = New-Item -ItemType Directory -Path (Join-Path $folder 'Assets')
        Copy-Item -LiteralPath (Join-Path $root 'Packaging/AgentMeter.png') -Destination $assets.FullName
    }
    & (Join-Path $hostTest 'AgentMeter.PowerToys.HostTests.exe')
    if ($LASTEXITCODE) { throw 'Host contract checks failed.' }

    $assets = Join-Path $stage 'Assets'
    Add-Type -AssemblyName System.Drawing
    $base = [Drawing.Image]::FromFile((Join-Path $assets 'AgentMeter.png'))
    try {
        foreach ($size in 44,50,150) {
            $name = if ($size -eq 50) { 'StoreLogo' } else { "Square$($size)x$($size)Logo" }
            $icon = [Drawing.Bitmap]::new($base, $size, $size)
            try { $icon.Save((Join-Path $assets "$name.png"),[Drawing.Imaging.ImageFormat]::Png) }
            finally { $icon.Dispose() }
        }
    } finally { $base.Dispose() }

    # Retain the version-specific .NET runtime and CsWinRT notices plus the
    # complete CLI license set, including the artwork license.
    $project = Get-Content (Join-Path $artifacts 'obj/AgentMeter.PowerToys/project.assets.json') -Raw | ConvertFrom-Json
    $packages = @($project.packageFolders.PSObject.Properties.Name)[0]
    $config = Get-Content (Join-Path $stage 'AgentMeter.PowerToys.runtimeconfig.json') -Raw | ConvertFrom-Json
    $runtime = ($config.runtimeOptions.includedFrameworks | Where-Object name -eq 'Microsoft.NETCore.App').version
    $notices = (New-Item -ItemType Directory -Path (Join-Path $stage 'Notices')).FullName
    Copy-Item -LiteralPath 'PowerToys-LICENSE.txt' -Destination $notices
    foreach ($name in 'LICENSE.TXT','THIRD-PARTY-NOTICES.TXT') {
        Copy-Item -LiteralPath (Join-Path $packages "microsoft.netcore.app.runtime.win-x64/$runtime/$name") -Destination $notices
    }
    foreach ($name in 'LICENSE','NOTICE.txt') {
        Copy-Item -LiteralPath (Join-Path $packages "microsoft.windows.cswinrt/2.3.1/$name") -Destination (Join-Path $notices "CsWinRT-$name")
    }
    $public = (New-Item -ItemType Directory -Path (Join-Path $stage 'Public')).FullName
    Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination $public

    [xml]$manifest = Get-Content AppxManifest.xml -Raw
    $manifest.Package.Identity.Publisher = $Publisher
    $manifest.Package.Identity.Version = "$numeric.0"
    $manifest.Save((Join-Path $stage 'AppxManifest.xml'))
    # Exclude debug data, never any dependency of the bundled CLI.
    Get-ChildItem -LiteralPath $stage -Filter '*.pdb' -File | Remove-Item
    $candidate = Join-Path $temp 'AgentMeter.msix'
    & $pack.FullName pack /d $stage /p $candidate /h SHA256
    if ($LASTEXITCODE) { throw 'MSIX validation failed.' }
    $expanded = Join-Path $temp 'unpacked'
    & $pack.FullName unpack /p $candidate /d $expanded
    if ($LASTEXITCODE) { throw 'MSIX could not be reopened.' }
    foreach ($file in Get-ChildItem -LiteralPath $stage -File -Recurse) {
        $relative = [IO.Path]::GetRelativePath($stage,$file.FullName)
        if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne
            (Get-FileHash -LiteralPath (Join-Path $expanded $relative)).Hash) {
            throw "Payload differs after packaging: $relative"
        }
    }
    Copy-Item -LiteralPath $candidate -Destination $artifact
    $hash = (Get-FileHash -LiteralPath $artifact -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$artifact.sha256","$hash  $([IO.Path]::GetFileName($artifact))" + [Environment]::NewLine)
    Write-Host "Verified unsigned package $artifact"
}
finally {
    Pop-Location
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $oldTelemetry
    Remove-Item -LiteralPath $temp -Recurse -Force
}
