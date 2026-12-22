<#
.SYNOPSIS
    Runner script for the HerdrServe Scheduled Task.
    Reads $data/herdr-serve/config.json, launches `herdr server`.

.DESCRIPTION
    The data directory is resolved through src/host-paths.ps1 (via
    Resolve-WinosServeDataDir), the same rule herdr-serve.ps1 uses. A missing
    config.json fails loudly instead of silently running with built-in defaults.
#>
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot "..\common\Serve.ps1")

$dataDir = Resolve-WinosServeDataDir
$servePaths = Get-WinosServeConfigPaths -DataDir $dataDir -Service "herdr-serve"

try {
    $settings = Read-WinosHerdrRunnerConfig -ConfigPath $servePaths.ConfigPath
} catch {
    [Console]::Error.WriteLine("herdr-serve runner: $($_.Exception.Message)")
    exit 1
}

# A non-elevated herdr server blocks ordinary same-account clients (other
# terminals, IDE plugins) from attaching. --allow-unelevated-clients opens the
# socket to those clients, at the cost of closing every pane on the server's
# elevated side. Configurable in config.json so the operator can flip it
# without editing this script.
try {
    if ($settings.AllowUnelevatedClients) {
        & $settings.Herdr server --allow-unelevated-clients
    } else {
        & $settings.Herdr server
    }
    if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }
    exit 0
} catch {
    [Console]::Error.WriteLine("herdr-serve runner: failed to start '$($settings.Herdr)': $($_.Exception.Message)")
    exit 1
}
