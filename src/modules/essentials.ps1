[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet("install","uninstall")]
    [string]$action
)

# Self-bootstrap: if vars.ps1 hasn't been sourced (run directly), source it.
if (-not $Storage) {
    . (Join-Path $PSScriptRoot "..\init.ps1")
}

# === Cursor API (loaded once per module, only when an action really runs) ===
function Initialize-CursorApi {
    if (-not ("WinAPI" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class WinAPI {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, string pvParam, uint fWinIni);
}
"@ -ErrorAction Stop | Out-Null
    }
}

# === Настройки ===
$InfPath = "$Storage\Windows\Cursor\default\Install.inf"
$SchemeName = "W11 Cursors Dark HDPI default (small) by Jepri Creations"
$DefaultScheme = "Windows Aero"

function Update-Cursor {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (-not $PSCmdlet.ShouldProcess("SystemParametersInfo", "Refresh cursor theme")) {
        return
    }
    Initialize-CursorApi
    [WinAPI]::SystemParametersInfo(0x0057, 0, $null, 0x01 -bor 0x02) | Out-Null
}

# === Проверка наличия файла ===
if ($action -eq "install" -and -not (Test-Path $InfPath)) {
    Write-Host "INF file not found: $InfPath" -ForegroundColor Red
    exit 1
}

# === Основная логика ===
switch ($action) {
    "install" {
        if (-not $PSCmdlet.ShouldProcess($SchemeName, "Install cursor theme")) {
            return
        }
        Write-Host "Installing cursor theme..." -ForegroundColor Cyan
        try {
            Initialize-CursorApi
            & rundll32.exe setupapi.dll,InstallHinfSection DefaultInstall 132 "$InfPath" | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "rundll32.exe failed to install the cursor scheme (exit code $LASTEXITCODE)."
            }
            Set-ItemProperty "HKCU:\Control Panel\Cursors" -Name "(Default)" -Value $SchemeName -ErrorAction Stop
            Update-Cursor
            Write-Host "Cursor scheme '$SchemeName' installed and applied." -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to install cursor scheme: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }

    "uninstall" {
        if (-not $PSCmdlet.ShouldProcess($SchemeName, "Uninstall cursor theme")) {
            return
        }
        Write-Host "Uninstalling cursor theme..." -ForegroundColor Cyan
        try {
            Initialize-CursorApi
            Set-ItemProperty "HKCU:\Control Panel\Cursors" -Name "(Default)" -Value $DefaultScheme -ErrorAction Stop
            Remove-ItemProperty -Path "HKCU:\Control Panel\Cursors\Schemes" -Name $SchemeName -ErrorAction SilentlyContinue
            Update-Cursor
            Write-Host "Cursor scheme reverted to '$DefaultScheme'." -ForegroundColor Green
        }
        catch {
            Write-Host "Failed to uninstall cursor scheme: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }
}

Write-Host "Done." -ForegroundColor White
