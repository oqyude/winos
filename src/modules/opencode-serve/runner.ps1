<#
.SYNOPSIS
    Runner script for OpenCode Serve Scheduled Task.
    Reads config.json + .env, launches opencode serve.

.DESCRIPTION
    The data directory is resolved through src/host-paths.ps1 (via
    Resolve-WinosServeDataDir), the same rule opencode-serve.ps1 uses. A missing
    config.json or password is a hard failure: the runner exits non-zero instead
    of launching an unauthenticated server on 0.0.0.0:4096.
#>
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot "..\common\Serve.ps1")

$dataDir = Resolve-WinosServeDataDir
$servePaths = Get-WinosServeConfigPaths -DataDir $dataDir -Service "opencode-serve"

try {
    $settings = Read-WinosOpenCodeRunnerConfig -ConfigPath $servePaths.ConfigPath -EnvPath $servePaths.EnvPath
} catch {
    [Console]::Error.WriteLine("opencode-serve runner: $($_.Exception.Message)")
    exit 1
}

if (-not $env:OPENCODE_SERVER_PASSWORD -and $settings.Password) {
    $env:OPENCODE_SERVER_PASSWORD = $settings.Password
}
if (-not $env:OPENCODE_SERVER_USERNAME -and $settings.Username) {
    $env:OPENCODE_SERVER_USERNAME = $settings.Username
}

try {
    & $settings.OpenCode serve --hostname $settings.Hostname --port $settings.Port
    if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }
    exit 0
} catch {
    [Console]::Error.WriteLine("opencode-serve runner: failed to start '$($settings.OpenCode)': $($_.Exception.Message)")
    exit 1
}
