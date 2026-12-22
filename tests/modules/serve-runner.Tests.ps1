BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
    $script:OpenCodeRunner = Join-Path $script:RepoRoot "src/modules/opencode-serve/runner.ps1"
    $script:HerdrRunner = Join-Path $script:RepoRoot "src/modules/herdr-serve/runner.ps1"
    $script:PsExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if (-not (Test-Path -LiteralPath $script:PsExe)) {
        $script:PsExe = (Get-Process -Id $PID).Path
    }

    function New-TestCaseDir {
        $dir = Join-Path $TestDrive ("case-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        return $dir
    }

    function New-FakeTool {
        param(
            [Parameter(Mandatory = $true)][string]$Dir,
            [Parameter(Mandatory = $true)][string]$Name
        )
        $path = Join-Path $Dir "$Name.ps1"
        @'
$lines = @(
    ($args -join '|')
    $(if ($env:OPENCODE_SERVER_PASSWORD) { 'password=set' } else { 'password=missing' })
    "username=$env:OPENCODE_SERVER_USERNAME"
)
$lines | Set-Content -LiteralPath $env:WINOS_FAKE_MARKER -Encoding utf8
exit 0
'@ | Set-Content -LiteralPath $path -Encoding utf8
        return $path
    }

    function New-MachineDataDir {
        param([Parameter(Mandatory = $true)][string]$HomePath)
        $dataDir = Join-Path (Join-Path (Join-Path $HomePath 'Storage') 'winos') 'data'
        New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
        return $dataDir
    }

    function Invoke-ServeRunner {
        param(
            [Parameter(Mandatory = $true)][string]$RunnerPath,
            [hashtable]$SetEnv = @{},
            [string[]]$RemoveEnv = @()
        )
        $allNames = @($SetEnv.Keys) + @($RemoveEnv)
        $saved = @{}
        foreach ($name in $allNames) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }
        $savedErrorActionPreference = $ErrorActionPreference
        try {
            foreach ($name in $RemoveEnv) {
                [Environment]::SetEnvironmentVariable($name, $null, 'Process')
            }
            foreach ($name in $SetEnv.Keys) {
                [Environment]::SetEnvironmentVariable($name, [string]$SetEnv[$name], 'Process')
            }
            # Windows PowerShell 5.1 turns a native command's redirected stderr
            # into a terminating error when ErrorActionPreference is Stop
            # (scripts/test.ps1 sets Stop). Keep stderr as data for this call.
            $ErrorActionPreference = 'Continue'
            $output = & $script:PsExe -NoProfile -ExecutionPolicy Bypass -File $RunnerPath 2>&1
            $code = $LASTEXITCODE
            return [PSCustomObject]@{
                ExitCode = $code
                Output   = (($output | ForEach-Object { [string]$_ }) -join "`n")
            }
        } finally {
            $ErrorActionPreference = $savedErrorActionPreference
            foreach ($name in $saved.Keys) {
                [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
            }
        }
    }
}

Describe "opencode-serve runner" {
    It "reads config and password from the resolved machine data dir" {
        $dir = New-TestCaseDir
        $homeDir = Join-Path $dir "home"
        New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
        $dataDir = New-MachineDataDir -HomePath $homeDir
        $cfgDir = Join-Path $dataDir "opencode-serve"
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
        $fake = New-FakeTool -Dir $dir -Name "fake-opencode"
        $marker = Join-Path $dir "marker.txt"

        @{
            hostname = "0.0.0.0"
            port     = 4096
            username = "opencode"
            opencode = $fake
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $cfgDir "config.json") -Encoding utf8
        'OPENCODE_SERVER_PASSWORD=test-secret' | Set-Content -LiteralPath (Join-Path $cfgDir ".env") -Encoding utf8

        $result = Invoke-ServeRunner -RunnerPath $script:OpenCodeRunner -SetEnv @{
            USERPROFILE          = $homeDir
            HOME                 = $homeDir
            WINOS_FAKE_MARKER    = $marker
        } -RemoveEnv @('OPENCODE_SERVER_PASSWORD', 'OPENCODE_SERVER_USERNAME')

        $result.ExitCode | Should -Be 0
        Test-Path -LiteralPath $marker | Should -BeTrue
        $written = Get-Content -LiteralPath $marker -Raw
        $written | Should -Match 'serve\|--hostname\|0\.0\.0\.0\|--port\|4096'
        $written | Should -Match 'password=set'
        $written | Should -Match 'username=opencode'
    }

    It "exits non-zero without launching when config.json is missing" {
        $dir = New-TestCaseDir
        $homeDir = Join-Path $dir "home"
        New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
        $dataDir = New-MachineDataDir -HomePath $homeDir
        $marker = Join-Path $dir "marker.txt"
        # Config dir intentionally does not exist in the machine store.

        $result = Invoke-ServeRunner -RunnerPath $script:OpenCodeRunner -SetEnv @{
            USERPROFILE       = $homeDir
            HOME              = $homeDir
            WINOS_FAKE_MARKER = $marker
        } -RemoveEnv @('OPENCODE_SERVER_PASSWORD', 'OPENCODE_SERVER_USERNAME')

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'config\.json not found'
        Test-Path -LiteralPath $marker | Should -BeFalse
    }

    It "exits non-zero without launching when no password is available" {
        $dir = New-TestCaseDir
        $homeDir = Join-Path $dir "home"
        New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
        $dataDir = New-MachineDataDir -HomePath $homeDir
        $cfgDir = Join-Path $dataDir "opencode-serve"
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
        $fake = New-FakeTool -Dir $dir -Name "fake-opencode"
        $marker = Join-Path $dir "marker.txt"

        @{
            hostname = "0.0.0.0"
            port     = 4096
            username = "opencode"
            opencode = $fake
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $cfgDir "config.json") -Encoding utf8

        $result = Invoke-ServeRunner -RunnerPath $script:OpenCodeRunner -SetEnv @{
            USERPROFILE       = $homeDir
            HOME              = $homeDir
            WINOS_FAKE_MARKER = $marker
        } -RemoveEnv @('OPENCODE_SERVER_PASSWORD', 'OPENCODE_SERVER_USERNAME')

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'OPENCODE_SERVER_PASSWORD is missing'
        Test-Path -LiteralPath $marker | Should -BeFalse
    }
}

Describe "herdr-serve runner" {
    It "starts herdr with --allow-unelevated-clients from the resolved machine data dir" {
        $dir = New-TestCaseDir
        $homeDir = Join-Path $dir "home"
        New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
        $dataDir = New-MachineDataDir -HomePath $homeDir
        $cfgDir = Join-Path $dataDir "herdr-serve"
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
        $fake = New-FakeTool -Dir $dir -Name "fake-herdr"
        $marker = Join-Path $dir "marker.txt"

        @{
            herdr                   = $fake
            allowUnelevatedClients  = $true
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $cfgDir "config.json") -Encoding utf8

        $result = Invoke-ServeRunner -RunnerPath $script:HerdrRunner -SetEnv @{
            USERPROFILE       = $homeDir
            HOME              = $homeDir
            WINOS_FAKE_MARKER = $marker
        }

        $result.ExitCode | Should -Be 0
        Test-Path -LiteralPath $marker | Should -BeTrue
        (Get-Content -LiteralPath $marker -Raw) | Should -Match 'server\|--allow-unelevated-clients'
    }

    It "starts herdr without the flag when allowUnelevatedClients is false" {
        $dir = New-TestCaseDir
        $homeDir = Join-Path $dir "home"
        New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
        $dataDir = New-MachineDataDir -HomePath $homeDir
        $cfgDir = Join-Path $dataDir "herdr-serve"
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
        $fake = New-FakeTool -Dir $dir -Name "fake-herdr"
        $marker = Join-Path $dir "marker.txt"

        @{
            herdr                   = $fake
            allowUnelevatedClients  = $false
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $cfgDir "config.json") -Encoding utf8

        $result = Invoke-ServeRunner -RunnerPath $script:HerdrRunner -SetEnv @{
            USERPROFILE       = $homeDir
            HOME              = $homeDir
            WINOS_FAKE_MARKER = $marker
        }

        $result.ExitCode | Should -Be 0
        $written = Get-Content -LiteralPath $marker -Raw
        $written | Should -Match '(?m)^server\r?$'
        $written | Should -Not -Match '--allow-unelevated-clients'
    }

    It "exits non-zero when herdr config.json is missing" {
        $dir = New-TestCaseDir
        $homeDir = Join-Path $dir "home"
        New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
        $dataDir = New-MachineDataDir -HomePath $homeDir
        $marker = Join-Path $dir "marker.txt"

        $result = Invoke-ServeRunner -RunnerPath $script:HerdrRunner -SetEnv @{
            USERPROFILE       = $homeDir
            HOME              = $homeDir
            WINOS_FAKE_MARKER = $marker
        }

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'config\.json not found'
        Test-Path -LiteralPath $marker | Should -BeFalse
    }
}
