# Install only on a disposable, GitHub-hosted Windows x64 builder. Local
# contributors should use swift.org's normal installation instructions.
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_ARCH -ne 'X64') {
    throw 'This installer is for the hosted Windows x64 CI job only.'
}
$installer = Join-Path $env:RUNNER_TEMP 'swift-toolchain.exe'
# Match microsoft/winget-pkgs manifests/s/Swift/Toolchain/6.4.4/Swift.Toolchain.installer.yaml, x64.
$url = 'https://download.swift.org/swift-6.4.4-release/windows10/swift-6.4.4-RELEASE/swift-6.4.4-RELEASE-windows10.exe'
$expected = 'ead2fd8269437d2fbb993f076f05d04824a93b685f0d290d0cedf4c35a51a525'
curl.exe --fail --silent --show-error --location --retry 3 --output $installer $url
if ($LASTEXITCODE -or (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne $expected) {
    throw 'Unexpected Swift 6.4.4 installer digest.'
}
$process = Start-Process -FilePath $installer -ArgumentList '/quiet /norestart' -Wait -PassThru
if ($process.ExitCode -notin 0,3010) { throw "Swift installation failed ($($process.ExitCode))." }

# Forward only the toolchain paths and SDK selection to later steps.
foreach ($scope in 'Machine','User') {
    foreach ($directory in [Environment]::GetEnvironmentVariable('Path', $scope) -split ';') {
        if ($directory -and $directory -notin ($env:PATH -split ';')) {
            [Environment]::ExpandEnvironmentVariables($directory) | Add-Content -Path $env:GITHUB_PATH
        }
    }
    foreach ($name in 'SDKROOT','SWIFT_SDKROOT','SWIFT_TOOLCHAIN','DEVELOPER_DIR','TOOLCHAINS') {
        $value = [Environment]::GetEnvironmentVariable($name, $scope)
        if ($value) { "$name=$value" | Add-Content -Path $env:GITHUB_ENV }
    }
}
