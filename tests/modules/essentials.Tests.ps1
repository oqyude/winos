Describe "essentials.ps1 loads" {
    BeforeAll {
        $script:ScriptPath = Join-Path $PSScriptRoot "../../src/modules/essentials.ps1"
        $script:PsExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if (-not (Test-Path -LiteralPath $script:PsExe)) {
            $script:PsExe = (Get-Process -Id $PID).Path
        }

        function Invoke-EssentialsChild {
            param(
                [Parameter(Mandatory = $true)][string]$WrapperText,
                [Parameter(Mandatory = $true)][string]$StorageDir,
                [Parameter(Mandatory = $true)][string]$MarkerPath
            )
            $wrapperPath = Join-Path $TestDrive ("ess-wrapper-" + [guid]::NewGuid().ToString('N') + ".ps1")
            Set-Content -LiteralPath $wrapperPath -Value $WrapperText -Encoding utf8

            $names = @('WINOS_ESS_SCRIPT', 'WINOS_ESS_STORAGE', 'WINOS_ESS_MARKER')
            $saved = @{}
            foreach ($name in $names) {
                $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            }
            try {
                [Environment]::SetEnvironmentVariable('WINOS_ESS_SCRIPT', $script:ScriptPath, 'Process')
                [Environment]::SetEnvironmentVariable('WINOS_ESS_STORAGE', $StorageDir, 'Process')
                [Environment]::SetEnvironmentVariable('WINOS_ESS_MARKER', $MarkerPath, 'Process')
                $output = & $script:PsExe -NoProfile -ExecutionPolicy Bypass -File $wrapperPath 2>&1
                $code = $LASTEXITCODE
                return [PSCustomObject]@{
                    ExitCode = $code
                    Output   = (($output | ForEach-Object { [string]$_ }) -join "`n")
                }
            } finally {
                foreach ($name in $names) {
                    [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
                }
            }
        }
    }

    It "exists" {
        Test-Path $script:ScriptPath | Should -Be $true
    }

    It "is valid PowerShell" {
        $errors = $null
        $tokens = $null
        [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors) | Out-Null
        $errors.Count | Should -Be 0
    }

    It "supports -WhatIf (state-changing)" {
        $cmd = Get-Command $script:ScriptPath
        $cmd.Parameters.ContainsKey("WhatIf") | Should -Be $true
    }

    It "supports -Confirm (state-changing)" {
        $cmd = Get-Command $script:ScriptPath
        $cmd.Parameters.ContainsKey("Confirm") | Should -Be $true
    }

    It "install -WhatIf calls none of the state-changing commands" {
        $dir = Join-Path $TestDrive ("whatif-install-" + [guid]::NewGuid().ToString('N'))
        $storage = Join-Path $dir "Storage"
        $infDir = Join-Path (Join-Path (Join-Path $storage "Windows") "Cursor") "default"
        New-Item -ItemType Directory -Path $infDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $infDir "Install.inf") -Value "x" -Encoding utf8
        $marker = Join-Path $dir "marker.txt"

        $wrapper = @'
$Storage = $env:WINOS_ESS_STORAGE
function Add-Type { [CmdletBinding()] param([string]$TypeDefinition) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Add-Type' }
function Set-ItemProperty { [CmdletBinding()] param([Parameter(Position = 0)][string]$Path, [string]$Name, $Value) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Set-ItemProperty' }
function Remove-ItemProperty { [CmdletBinding()] param([string]$Path, [string]$Name) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Remove-ItemProperty' }
function rundll32.exe { Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'rundll32'; $global:LASTEXITCODE = 0 }
. $env:WINOS_ESS_SCRIPT -action install -WhatIf
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@

        $result = Invoke-EssentialsChild -WrapperText $wrapper -StorageDir $storage -MarkerPath $marker

        $result.ExitCode | Should -Be 0
        Test-Path -LiteralPath $marker | Should -BeFalse
    }

    It "uninstall -WhatIf calls none of the state-changing commands" {
        $dir = Join-Path $TestDrive ("whatif-uninstall-" + [guid]::NewGuid().ToString('N'))
        $storage = Join-Path $dir "Storage"
        New-Item -ItemType Directory -Path $storage -Force | Out-Null
        $marker = Join-Path $dir "marker.txt"

        $wrapper = @'
$Storage = $env:WINOS_ESS_STORAGE
function Add-Type { [CmdletBinding()] param([string]$TypeDefinition) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Add-Type' }
function Set-ItemProperty { [CmdletBinding()] param([Parameter(Position = 0)][string]$Path, [string]$Name, $Value) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Set-ItemProperty' }
function Remove-ItemProperty { [CmdletBinding()] param([string]$Path, [string]$Name) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Remove-ItemProperty' }
function rundll32.exe { Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'rundll32'; $global:LASTEXITCODE = 0 }
. $env:WINOS_ESS_SCRIPT -action uninstall -WhatIf
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@

        $result = Invoke-EssentialsChild -WrapperText $wrapper -StorageDir $storage -MarkerPath $marker

        $result.ExitCode | Should -Be 0
        Test-Path -LiteralPath $marker | Should -BeFalse
    }

    It "install exits non-zero and stops when rundll32 fails" {
        $dir = Join-Path $TestDrive ("fail-rundll-" + [guid]::NewGuid().ToString('N'))
        $storage = Join-Path $dir "Storage"
        $infDir = Join-Path (Join-Path (Join-Path $storage "Windows") "Cursor") "default"
        New-Item -ItemType Directory -Path $infDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $infDir "Install.inf") -Value "x" -Encoding utf8
        $marker = Join-Path $dir "marker.txt"

        $wrapper = @'
$Storage = $env:WINOS_ESS_STORAGE
function Add-Type { [CmdletBinding()] param([string]$TypeDefinition) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Add-Type' }
function Set-ItemProperty { [CmdletBinding()] param([Parameter(Position = 0)][string]$Path, [string]$Name, $Value) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Set-ItemProperty' }
function Remove-ItemProperty { [CmdletBinding()] param([string]$Path, [string]$Name) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Remove-ItemProperty' }
function rundll32.exe { Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'rundll32'; $global:LASTEXITCODE = 7 }
. $env:WINOS_ESS_SCRIPT -action install
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@

        $result = Invoke-EssentialsChild -WrapperText $wrapper -StorageDir $storage -MarkerPath $marker

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'rundll32\.exe failed'
        $markerText = if (Test-Path -LiteralPath $marker) { Get-Content -LiteralPath $marker -Raw } else { '' }
        $markerText | Should -Match 'rundll32'
        $markerText | Should -Not -Match 'Set-ItemProperty'
    }

    It "uninstall exits non-zero when Set-ItemProperty fails" {
        $dir = Join-Path $TestDrive ("fail-setitem-" + [guid]::NewGuid().ToString('N'))
        $storage = Join-Path $dir "Storage"
        New-Item -ItemType Directory -Path $storage -Force | Out-Null
        $marker = Join-Path $dir "marker.txt"

        $wrapper = @'
$Storage = $env:WINOS_ESS_STORAGE
function Add-Type { [CmdletBinding()] param([string]$TypeDefinition) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Add-Type' }
function Set-ItemProperty { [CmdletBinding()] param([Parameter(Position = 0)][string]$Path, [string]$Name, $Value) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Set-ItemProperty'; throw 'registry write failed' }
function Remove-ItemProperty { [CmdletBinding()] param([string]$Path, [string]$Name) Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'Remove-ItemProperty' }
function rundll32.exe { Add-Content -LiteralPath $env:WINOS_ESS_MARKER -Value 'rundll32'; $global:LASTEXITCODE = 0 }
. $env:WINOS_ESS_SCRIPT -action uninstall
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@

        $result = Invoke-EssentialsChild -WrapperText $wrapper -StorageDir $storage -MarkerPath $marker

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'registry write failed'
        $markerText = if (Test-Path -LiteralPath $marker) { Get-Content -LiteralPath $marker -Raw } else { '' }
        $markerText | Should -Match 'Set-ItemProperty'
    }
}
