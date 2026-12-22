[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet("setup", "remove", "status", "start", "stop")]
    [string]$action
)

# Self-bootstrap: if vars.ps1 hasn't been sourced (run directly), source it.
if (-not $Storage) {
    . (Join-Path $PSScriptRoot "..\init.ps1")
}

. (Join-Path $PSScriptRoot "common\Serve.ps1")

$serviceName = "OpenCodeServe"
$servePaths = Get-WinosServeConfigPaths -DataDir $data -Service "opencode-serve"
$configDir = $servePaths.ConfigDir
$configFile = $servePaths.ConfigPath
$envFile = $servePaths.EnvPath
$runnerScript = Join-Path (Join-Path $PSScriptRoot "opencode-serve") "runner.ps1"

switch ($action) {
    "setup" {
        # Gate the side effects (configDir/config.json write + .env password
        # prompt + Register-ScheduledTask) behind ShouldProcess so `-WhatIf`
        # truly is a no-op. Same shape as herdr-serve setup: the password
        # prompt is intentionally inside the gate -- a dry run must not
        # interactively ask for a secret.
        if (-not $PSCmdlet.ShouldProcess($serviceName, "Install opencode-serve scheduled task")) {
            return
        }

        # 1. Verify opencode is in PATH
        try {
            $opencodePath = (Get-Command "opencode" -ErrorAction Stop).Source
        }
        catch {
            Write-Host "opencode not found in PATH. Install it first." -ForegroundColor Red
            exit 1
        }

        # 2. Create configDir
        if (-not (Test-Path $configDir)) {
            New-Item -ItemType Directory -Path $configDir -Force | Out-Null
        }

        # 3. Create/update config.json
        $config = @{
            hostname = "0.0.0.0"
            port     = 4096
            username = "opencode"
            opencode = $opencodePath
        }
        $config | ConvertTo-Json | Set-Content -Path $configFile -Encoding utf8

        # 4. Prompt for password if no .env and no env var
        if (-not (Test-Path $envFile) -and -not $env:OPENCODE_SERVER_PASSWORD) {
            $password = Read-Host "Enter OPENCODE_SERVER_PASSWORD (leave empty to skip)"
            if ($password) {
                "OPENCODE_SERVER_PASSWORD=$password" | Set-Content -Path $envFile -Encoding utf8 -ErrorAction Stop
                # Protect file: current user read-only, no inheritance, then read
                # the ACL back and verify it. On failure remove the newly written
                # secret rather than leaving it with inherited permissions.
                try {
                    Protect-WinosSecretFile -Path $envFile
                } catch {
                    Remove-Item -LiteralPath $envFile -Force -ErrorAction SilentlyContinue
                    Write-Host "Failed to secure ${envFile}: $($_.Exception.Message)" -ForegroundColor Red
                    exit 1
                }
            }
        }

        # 5. Register Scheduled Task
        $action_task = New-ScheduledTaskAction -Execute "powershell.exe" -Argument @"
-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "$runnerScript"
"@

        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME

        $settings = New-ScheduledTaskSettingsSet `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) `
            -ExecutionTimeLimit 0

        Register-ScheduledTask -TaskName $serviceName -Action $action_task `
            -Trigger $trigger -Settings $settings -User $env:USERNAME `
            -RunLevel Limited -Force | Out-Null

        Write-Host "OpenCode Serve service installed. Starting..." -ForegroundColor Green
        Start-ScheduledTask -TaskName $serviceName | Out-Null
    }

    "remove" {
        if (-not $PSCmdlet.ShouldProcess($serviceName, "Remove opencode-serve scheduled task")) {
            return
        }

        Stop-ScheduledTask -TaskName $serviceName -ErrorAction SilentlyContinue | Out-Null
        Unregister-ScheduledTask -TaskName $serviceName -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
        if (Test-Path $configDir) {
            Remove-Item -Path $configDir -Recurse -Force | Out-Null
        }
        Write-Host "OpenCode Serve service removed." -ForegroundColor Yellow
    }

    "status" {
        $task = Get-ScheduledTask -TaskName $serviceName -ErrorAction SilentlyContinue
        if (-not $task) {
            Write-Host "OpenCode Serve: NOT INSTALLED" -ForegroundColor Red
            exit 1
        }

        $info = Get-ScheduledTaskInfo -TaskName $serviceName -ErrorAction SilentlyContinue
        $status = $task.State
        $color = switch ($status) {
            "Ready"    { "Green" }
            "Running"  { "Green" }
            "Disabled" { "Red" }
            default    { "Yellow" }
        }

        Write-Host "OpenCode Serve:" -ForegroundColor Cyan
        Write-Host "  State:       " -NoNewline; Write-Host $status -ForegroundColor $color
        Write-Host "  Last Run:    $($info.LastRunTime)" -ForegroundColor DarkGray
        Write-Host "  Last Result: $($info.LastTaskResult)" -ForegroundColor DarkGray
        Write-Host "  Next Run:    $($info.NextRunTime)" -ForegroundColor DarkGray

        # Check if opencode serve process is running. Get-CimInstance works in
        # Windows PowerShell 5.1 as well as PowerShell 7 (the Process object's
        # CommandLine property does not exist under 5.1).
        $proc = @(Get-WinosServeProcess -Name "opencode" -CommandLinePattern "serve")
        if ($proc.Count -gt 0) {
            Write-Host "  Process:     " -NoNewline; Write-Host "Running (PID: $($proc[0].Id))" -ForegroundColor Green
        }
        else {
            Write-Host "  Process:     " -NoNewline; Write-Host "Not running" -ForegroundColor Red
        }

        if (Test-Path $configFile) {
            $cfg = Get-Content $configFile -Raw | ConvertFrom-Json
            Write-Host "  Config:      http://$($cfg.hostname):$($cfg.port) (user: $($cfg.username))" -ForegroundColor DarkGray
        }
    }

    "start" {
        if ($PSCmdlet.ShouldProcess($serviceName, "Start opencode-serve task")) {
            Start-ScheduledTask -TaskName $serviceName -ErrorAction Stop | Out-Null
            Write-Host "OpenCode Serve started." -ForegroundColor Green
        }
    }

    "stop" {
        if ($PSCmdlet.ShouldProcess($serviceName, "Stop opencode-serve task")) {
            Stop-ScheduledTask -TaskName $serviceName -ErrorAction Stop | Out-Null
            Write-Host "OpenCode Serve stopped." -ForegroundColor Yellow
        }
    }
}
