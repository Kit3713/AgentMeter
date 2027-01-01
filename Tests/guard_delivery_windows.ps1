# Test only. Register a disposable provider on a fresh hosted VM and remove
# that exact provider on exit. No change to Security, audit policy or SACLs.
$ErrorActionPreference = "Stop"
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne "true" -or
    $env:RUNNER_ENVIRONMENT -ne "github-hosted" -or $env:RUNNER_OS -ne "Windows" -or
    $env:RUNNER_ARCH -ne "X64" -or $env:GITHUB_REPOSITORY -ne "Kit3713/AgentMeter" -or
    $env:GITHUB_EVENT_NAME -ne "push" -or $env:AGENTMETER_TEST_CHANNEL -ne "1" -or
    $env:GITHUB_RUN_ID -notmatch '^[0-9]+$' -or -not $env:RUNNER_TEMP) {
    throw "Only the dedicated disposable Windows runner is supported."
}
$known = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WINEVT"
if ((Test-Path -LiteralPath "$known\Publishers\{F9068CEE-7812-488C-88C0-B4DA3EE4D011}") -or
    (Test-Path -LiteralPath "$known\Channels\AgentMeter-Test-PrivateReview/Operational")) {
    throw "Test publisher already present."
}
$kits = Join-Path ([Environment]::GetFolderPath("ProgramFilesX86")) "Windows Kits\10\bin"
$sdk = Get-ChildItem -LiteralPath $kits -Directory | Where-Object {
    $_.Name -match '^10\.0\.[0-9]+\.0$' -and (Test-Path "$($_.FullName)\x64\mc.exe") -and
    (Test-Path "$($_.FullName)\x64\rc.exe")
} | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (-not $sdk) { throw "Windows SDK required." }
$tools = Join-Path $sdk.FullName x64
$temp = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP "AgentMeter-Test-$([guid]::NewGuid())")
$wevt = Join-Path $env:SystemRoot "System32\wevtutil.exe"
Push-Location $temp.FullName
try {
    $resource = Join-Path $temp.FullName GuardPublisher.dll
    $manifest = Get-Content -LiteralPath "$PSScriptRoot\GuardPublisher.man" -Raw
    $manifest.Replace("AMFIXTURERESOURCE", [Security.SecurityElement]::Escape($resource)) |
        Set-Content -LiteralPath GuardPublisher.man -Encoding utf8NoBOM
    & "$tools\mc.exe" -um GuardPublisher.man
    if ($LASTEXITCODE) { throw "Manifest compilation failed." }
    & "$tools\rc.exe" /nologo /fo GuardPublisher.res GuardPublisher.rc
    if ($LASTEXITCODE) { throw "Resource compilation failed." }
    & lld-link /dll /noentry /machine:x64 /out:GuardPublisher.dll GuardPublisher.res
    if ($LASTEXITCODE) { throw "Resource-only DLL build failed." }
    $header = Get-Content -LiteralPath GuardPublisher.h -Raw
    if ($header -notmatch '\bEVENT_DESCRIPTOR\s+(AMTESTREAD\w*)\s*=') { throw "Expected test descriptor." }
    $symbol = $Matches[1]
    & clang -std=c11 -Wall -Wextra -Werror "-DAM_TEST_DESCRIPTOR=$symbol" -isystem $temp.FullName -I "$PSScriptRoot\..\SharedCore\include" "$PSScriptRoot\GuardDeliveryWindows.c" -o delivery.exe -lwevtapi -ladvapi32 -luserenv
    if ($LASTEXITCODE) { throw "Test executable compilation failed." }
    & $wevt im GuardPublisher.man
    if ($LASTEXITCODE) { throw "Could not register the disposable test provider." }
    try {
        & .\delivery.exe
        if ($LASTEXITCODE) { throw "Synthetic delivery failed." }
    } finally {
        & $wevt um GuardPublisher.man
        if ($LASTEXITCODE) { throw "Test publisher removal failed." }
        Write-Host "Removed the disposable test publisher."
    }
} finally {
    Pop-Location
}
