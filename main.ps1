<#
.SYNOPSIS
    winos — Symlink orchestrator and Windows configuration manager.
.DESCRIPTION
    Manages application config persistence via symlinks, cursor themes,
    and background services.
.PARAMETER Module
    Module: symlink-manager, essentials, plugin-manager, scheduler, service.
.PARAMETER Name
    For modules: the action (plan, apply, snapshot, install, uninstall,
    status).
    For service: the service name (e.g. opencode-serve).
.PARAMETER SubAction
    For service: the action (setup, remove, status, start, stop).
.PARAMETER Help
    Show this help message.
.PARAMETER Version
    Show version.
.EXAMPLE
    winos symlink-manager plan
    winos scheduler plan
    winos service opencode-serve status
    winos --help
#>
param(
    [Parameter(Position = 0)]
    [string]$Module,

    [Parameter(Position = 1)]
    [string]$Name,

    [Parameter(Position = 2)]
    [string]$SubAction,

    [switch]$Help,
    [switch]$Version,
    [switch]$Force
)

. (Join-Path $PSScriptRoot "./src/init.ps1")

# Help / Version (handle both -File and -Command invocation modes)
if ($Help -or $Module -eq '--help' -or $Module -eq '-?') { Get-Help $PSCommandPath -Detailed; exit 0 }
if ($Version -or $Module -eq '--version') { Write-Output "winos v0.1.2"; exit 0 }

# CLI mode
if ($Module) {
    # --- Service routing: winos service <name> <action> ---
    #
    # Two-level grammar kept for callers who think in "services" rather than
    # in module verbs. serviceKey is the registry key whose Alias matches
    # $Name. The alias->module map is derived from $modules (see below) so a
    # future nested service definition only needs to be registered in one
    # place.
    if ($Module -eq "service") {
        # Derived from $modules rather than hand-kept: any entry whose action
        # set contains 'setup' is a service, and its Alias is its public name
        # under the `service <name> <action>` two-level grammar. Adding a
        # service = one edit in $modules; the map cannot drift. Same
        # single-source-of-truth pattern as $moduleAliases below.
        $serviceAliases = @{}
        foreach ($entry in $modules.GetEnumerator()) {
            if (-not $entry.Value.ContainsKey('Alias'))    { continue }
            if ($entry.Value.Actions -notcontains 'setup') { continue }
            $serviceAliases[$entry.Value.Alias] = $entry.Key
        }

        $serviceKey = $serviceAliases[$Name]
        if (-not $serviceKey) {
            Write-Error "Unknown service '$Name'. Valid: $($serviceAliases.Keys -join ', ')"
            exit 1
        }
        if (-not $SubAction) {
            Write-Error "Service '$Name' requires an action: $($modules[$serviceKey].Actions -join ', ')"
            exit 1
        }
        if ($modules[$serviceKey].Actions -notcontains $SubAction) {
            Write-Error "Invalid action '$SubAction' for service '$Name'. Valid: $($modules[$serviceKey].Actions -join ', ')"
            exit 1
        }
        $global:LASTEXITCODE = 0
        & $modules[$serviceKey].Path $SubAction -Force:$Force
        $exitCode = $LASTEXITCODE
        if ($null -eq $exitCode) { $exitCode = 0 }
        # Set the host exit code too: when main is dot-sourced (tests), `exit`
        # only leaves the dot-sourced script and the process would exit 0.
        $Host.SetShouldExit($exitCode)
        exit $exitCode
    }

    # --- Direct module routing: winos <module> <action> ---
    #
    # Derived from the $modules registry in src/vars.ps1 rather than restated
    # here. Two hand-kept copies of the same action lists drift apart silently --
    # adding a verb to the registry would leave the CLI still rejecting it, with
    # no error anywhere. Entries carrying no Alias (Service Manager) are reached
    # through the `service <name> <action>` grammar handled above, so they are
    # skipped here and stay menu-only.
    $moduleAliases = @{}
    $validActions  = @{}
    foreach ($entry in $modules.GetEnumerator()) {
        if (-not $entry.Value.ContainsKey('Alias')) { continue }
        $moduleAliases[$entry.Value.Alias] = $entry.Key
        $validActions[$entry.Key]            = $entry.Value.Actions
    }

    $moduleKey = $moduleAliases[$Module]
    if (-not $moduleKey) {
        Write-Error "Unknown module '$Module'. Valid: $($moduleAliases.Keys -join ', ') or 'service'"
        exit 1
    }
    if (-not $Name) {
        Write-Error "Module '$Module' requires an action: $($validActions[$moduleKey] -join ', ')"
        exit 1
    }
    if ($validActions[$moduleKey] -notcontains $Name) {
        Write-Error "Invalid action '$Name' for '$Module'. Valid: $($validActions[$moduleKey] -join ', ')"
        exit 1
    }
    $global:LASTEXITCODE = 0
    & $modules[$moduleKey].Path $Name -Force:$Force
    $exitCode = $LASTEXITCODE
    if ($null -eq $exitCode) { $exitCode = 0 }
    # Set the host exit code too: when main is dot-sourced (tests), `exit`
    # only leaves the dot-sourced script and the process would exit 0.
    $Host.SetShouldExit($exitCode)
    exit $exitCode
}

# No args → interactive menu (existing code follows)

function Show-Menu {
    param(
        [string]$Title,
        [string[]]$Items,
        [string[]]$Descriptions,
        [string]$BackLabel = $null
    )
    $width = 40
    Write-Host ""
    Write-Host "  $($Title)" -ForegroundColor Cyan
    Write-Host "  $('─' * $width)" -ForegroundColor DarkGray
    if ($BackLabel) {
        Write-Host "  [0]" -NoNewline -ForegroundColor Yellow
        Write-Host " $BackLabel" -ForegroundColor DarkGray
    }
    for ($i = 0; $i -lt $Items.Count; $i++) {
        $num = "  [$($i + 1)]"
        $name = " $($Items[$i])"
        $desc = if ($Descriptions -and $Descriptions[$i]) { " — $($Descriptions[$i])" } else { "" }
        Write-Host $num -NoNewline -ForegroundColor Yellow
        Write-Host $name -NoNewline -ForegroundColor White
        Write-Host $desc -ForegroundColor DarkGray
    }
    Write-Host "  $('─' * $width)" -ForegroundColor DarkGray
    Write-Host ""
}

function Read-Choice {
    param([string]$Prompt, [int]$MaxChoice, [switch]$AllowZero)
    do {
        $raw = Read-Host "  $Prompt"
        # Empty/null input → no console (pipied stdin) → bail out
        if ([string]::IsNullOrEmpty($raw)) { exit 0 }
        if ($AllowZero -and $raw -eq "0") { return 0 }
        $num = $raw -as [int]
        if ($null -ne $num -and $num -ge 1 -and $num -le $MaxChoice) { return $num }
        Write-Host "  Invalid, try again" -ForegroundColor Yellow
    } while ($true)
}

# Read-Confirm -- Yes/No prompt that defaults to No.
#
# Deliberately does NOT share Read-Choice's empty-input behaviour: there, empty
# means "no console attached, leave". Here it means "hit Enter", and Enter must
# never be the answer that runs a destructive verb. Re-prompt instead of
# accepting, so the user has to type the word.
function Read-Confirm {
    param([string]$Prompt)
    while ($true) {
        $raw = (Read-Host "  $Prompt").Trim()
        if ($raw -eq "")   { return $false }
        if ($raw -match '^(y|yes)$') { return $true }
        if ($raw -match '^(n|no)$')  { return $false }
        Write-Host "  Answer y or n" -ForegroundColor Yellow
    }
}

$moduleNames = $modules.Keys | Sort-Object

:menu while ($true) {
    $descs = $moduleNames | ForEach-Object { $modules[$_].Description }
    Show-Menu -Title "winos" -Items $moduleNames -Descriptions $descs
    $modIdx = Read-Choice -Prompt "Select module" -MaxChoice $moduleNames.Count -AllowZero
    if ($modIdx -eq 0) { exit 0 }
    $selectedModule = $moduleNames[$modIdx - 1]

    :actions while ($true) {
        $actions = $modules[$selectedModule].Actions
        $risky  = @($modules[$selectedModule]['Destructive'])
        Show-Menu -Title $selectedModule -Items $actions -BackLabel "Back"
        $actIdx = Read-Choice -Prompt "Select action" -MaxChoice $actions.Count -AllowZero
        if ($actIdx -eq 0) { continue menu }
        $selectedAction = $actions[$actIdx - 1]

        Write-Host ""
        Write-Host "  ▸ $selectedModule → $selectedAction" -ForegroundColor Green
        Write-Host ""

        # A destructive verb must never run on a single keypress: `revert` drops
        # every junction, `adopt` overwrites state/plugin-deployment.json. Offer the
        # -WhatIf preview first so the usual answer is "show me, don't touch".
        $whatIf = $false
        if ($risky -contains $selectedAction) {
            Write-Host "  This action changes system state." -ForegroundColor Yellow
            if (Read-Confirm "Preview only (-WhatIf)? [y/N]") { $whatIf = $true }
            elseif (-not (Read-Confirm "Run for real? [y/N]")) {
                Write-Host "  Cancelled." -ForegroundColor DarkGray
                Write-Host ""
                break actions
            }
        }

        & $modules[$selectedModule].Path $selectedAction -Force:$Force -WhatIf:$whatIf

        # A child script signals trouble through its exit code, not by throwing
        # here. Swallowing it made a failed action look identical to a silent
        # success and the menu just bounced back to the module list.
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
            Write-Host ""
            Write-Host ("  Action finished with exit code {0}." -f $LASTEXITCODE) -ForegroundColor Red
        }
        break actions
    }
}
