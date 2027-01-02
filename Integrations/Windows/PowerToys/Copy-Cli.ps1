# Shared by both packaged Windows companions. Input is the current trusted
# Packaging/Qt/windows.ps1 output, never an installed application or PATH.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$CliDirectory,
    [Parameter(Mandatory)][string]$Destination
)
$ErrorActionPreference = 'Stop'
$source = Get-Item -LiteralPath $CliDirectory -Force
if (!$source.PSIsContainer -or $source.Name -ne 'AgentMeter-CLI' -or
    ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Test-Path -LiteralPath $Destination)) {
    throw 'Use the official AgentMeter-CLI staging directory and a new destination.'
}
$payload = @(Get-ChildItem -LiteralPath $source.FullName -Force)
foreach ($required in 'agentmeter.exe','AgentMeterEngine.dll','Qt6Core.dll','Qt6Network.dll','swiftCore.dll','LICENSE','NOTICE.txt','licenses') {
    if ($required -notin $payload.Name) { throw "Missing CLI component $required" }
}
foreach ($file in $payload) {
    if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked CLI components are not supported.' }
    if ($file.Name -eq 'licenses') {
        if (!$file.PSIsContainer) { throw 'Missing CLI licenses folder.' }
        $licenses = @(Get-ChildItem -LiteralPath $file.FullName -Force)
        foreach ($required in 'Swift.txt','LobeHub-icons.txt','LGPL-3.0-only.txt') {
            if ($required -notin $licenses.Name) { throw "Missing CLI license $required" }
        }
        foreach ($notice in $licenses) {
            if ($notice.PSIsContainer -or $notice.Extension -notin '','.txt','.md','.chromium' -or
                ($notice.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected CLI license entry.' }
        }
    } elseif ($file.PSIsContainer -or ($file.Extension -ne '.dll' -and
              $file.Name -notin 'agentmeter.exe','LICENSE','NOTICE.txt')) {
        throw 'Unexpected file in headless CLI stage.'
    }
}
$target = New-Item -ItemType Directory -Path $Destination
foreach ($file in $payload) {
    if ($file.PSIsContainer) {
        $licensesTarget = New-Item -ItemType Directory -Path (Join-Path $target.FullName 'licenses')
        foreach ($notice in $licenses) {
            Copy-Item -LiteralPath $notice.FullName -Destination $licensesTarget.FullName
        }
    } else {
        Copy-Item -LiteralPath $file.FullName -Destination $target.FullName
    }
}
