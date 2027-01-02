#requires -Version 7.3
# Local inputs only. Never loads the skin or invokes the packaged reader.
[CmdletBinding(DefaultParameterSetName='Archive')]
param(
    [Parameter(Mandatory,ParameterSetName='Archive')][string]$OutputDirectory,
    [Parameter(Mandatory,ParameterSetName='Archive')][string]$CliDirectory,
    [Parameter(Mandatory,ParameterSetName='Verify')][switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$VerifyOnly -and (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64')) {
    throw 'Use x64 Windows for packaging or -VerifyOnly for synthetic checks.'
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
if (!$VerifyOnly) {
    $cli = (Resolve-Path -LiteralPath $CliDirectory).Path
    if (!(Test-Path -LiteralPath $OutputDirectory)) {
        New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
    }
    $out = (Resolve-Path -LiteralPath $OutputDirectory).Path
}
$python = if ($IsWindows) { 'python' } else { 'python3' }
$version = & $python -B (Join-Path $repo 'Packaging/Qt/release_version.py')
if ($LASTEXITCODE -or $version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { throw 'Invalid release version.' }
$cache = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { Join-Path $HOME '.nuget/packages' }
if (!(Test-Path -LiteralPath (Join-Path $cache 'microsoft.netcore.app.runtime.win-x64'))) {
    throw 'Use the existing .NET 10 win-x64 package cache from the Windows companion build.'
}
$scratch = [IO.Directory]::CreateTempSubdirectory('AgentMeter-Rainmeter-').FullName
$build = Join-Path $scratch 'build'
$fixtures = Join-Path $scratch 'fixtures'
$root = Join-Path $scratch 'AgentMeter'
$resources = Join-Path $root '@Resources'
$reader = Join-Path $resources 'Reader'
$telemetry = $env:DOTNET_CLI_TELEMETRY_OPTOUT
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$options = @('-c','Release','-m:2','--artifacts-path',$build,"-p:RestoreSources=$cache",
    '-p:NuGetAudit=false','-p:UseSharedCompilation=false')
function Invoke-RainmeterBuild {
    & dotnet @args
    if ($LASTEXITCODE) { throw 'Rainmeter reader build or synthetic checks failed.' }
}

Push-Location $PSScriptRoot
try {
    Invoke-RainmeterBuild build Tests/AgentMeter.Rainmeter.Tests.csproj @options
    $bin = Join-Path $build 'bin/AgentMeter.Rainmeter.Tests/release'
    $paint = Join-Path $repo 'SharedCore/QuotaMark.c'
    if ($IsWindows) {
        & clang -std=c11 -O2 -Wall -Wextra -Werror -shared $paint -o (Join-Path $bin 'AgentMeterQuotaMark.dll') -Xlinker '/EXPORT:am_quota_mark'
    } elseif ($IsMacOS) {
        & clang -std=c11 -O2 -Wall -Wextra -Werror -dynamiclib $paint -o (Join-Path $bin 'libAgentMeterQuotaMark.dylib')
    } else {
        & clang -std=c11 -O2 -Wall -Wextra -Werror -shared -fPIC $paint -lm -o (Join-Path $bin 'libAgentMeterQuotaMark.so')
    }
    if ($LASTEXITCODE) { throw 'Could not compile the shared plan renderer.' }
    Invoke-RainmeterBuild (Join-Path $bin 'AgentMeter.Rainmeter.Tests.dll') $fixtures
    Invoke-RainmeterBuild publish AgentMeter.Rainmeter.csproj @options -r win-x64 --self-contained true -o $reader "-p:Version=$version"
    & $python -B skin.py $root $fixtures
    if ($LASTEXITCODE) { throw 'Skin assembly failed.' }
    & $python -B Tests/check_skin.py $root $fixtures
    if ($LASTEXITCODE) { throw 'Skin controls, parsing or artwork verification failed.' }
    $notices = (New-Item -ItemType Directory -Path (Join-Path $resources 'Notices')).FullName
    Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $notices
    Copy-Item -LiteralPath 'README.md' -Destination $resources
    $info = Get-Content (Join-Path $reader 'AgentMeter.Rainmeter.runtimeconfig.json') -Raw | ConvertFrom-Json
    $runtime = ($info.runtimeOptions.includedFrameworks | Where-Object name -eq 'Microsoft.NETCore.App').version
    foreach ($item in 'LICENSE.TXT','THIRD-PARTY-NOTICES.TXT') {
        Copy-Item -LiteralPath (Join-Path $cache "microsoft.netcore.app.runtime.win-x64/$runtime/$item") -Destination $notices
    }
    if ($VerifyOnly) {
        & $python -B Tests/package.py $root --synthetic
        if ($LASTEXITCODE) { throw 'Failed the synthetic Rainmeter archive checks.' }
        return
    }
    & (Join-Path $PSScriptRoot '../PowerToys/Copy-Cli.ps1') -CliDirectory $cli -Destination (Join-Path $reader 'AgentMeter-CLI')
    $candidate = Join-Path $scratch 'candidate.zip'
    & $python -B Tests/package.py $root $candidate
    if ($LASTEXITCODE) { throw 'Failed the Rainmeter archive round trip.' }
    $zip = Join-Path $out "AgentMeter-Rainmeter-$version-x64.zip"
    if ((Test-Path -LiteralPath $zip) -or (Test-Path -LiteralPath "$zip.sha256")) { throw 'Choose a fresh output directory.' }
    [IO.File]::Copy($candidate, $zip, $false)
    $sum = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$zip.sha256", "$sum  $([IO.Path]::GetFileName($zip))" + [Environment]::NewLine)
    Write-Host "Verified portable Rainmeter skin $zip"
}
finally {
    Pop-Location
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = $telemetry
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
