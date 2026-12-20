BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
    $script:HelperPath = Join-Path $script:RepoRoot "src/modules/common/Serve.ps1"
    $script:OpenCodeServeModule = Join-Path $script:RepoRoot "src/modules/opencode-serve.ps1"
    $script:PsExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if (-not (Test-Path -LiteralPath $script:PsExe)) {
        $script:PsExe = (Get-Process -Id $PID).Path
    }
    . $script:HelperPath
    . (Join-Path (Join-Path $script:RepoRoot "src") "host-paths.ps1")

    $script:UserSid = 'S-1-5-21-1-2-3-1000'
    $script:SystemSid = 'S-1-5-18'
    $script:AdminSid = 'S-1-5-32-544'
    $script:OtherSid = 'S-1-5-21-9-9-9-2000'

    function New-FakeAclRule {
        param(
            [string]$Identity,
            [string]$Type = 'Allow',
            [bool]$Inherited = $false
        )
        [PSCustomObject]@{
            IdentityReference = $Identity
            AccessControlType = $Type
            IsInherited       = $Inherited
        }
    }

    function New-FakeAcl {
        param(
            [bool]$Protected = $true,
            [object[]]$Rules = @()
        )
        [PSCustomObject]@{
            AreAccessRulesProtected = $Protected
            Access                  = $Rules
        }
    }
}

Describe "Test-WinosSecretAcl" {
    It "accepts a protected ACL with only the current user" {
        $acl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:UserSid)
        )
        $result = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $script:UserSid

        $result.Ok | Should -BeTrue
        @($result.Problems).Count | Should -Be 0
    }

    It "accepts SYSTEM and Administrators alongside the current user" {
        $acl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:UserSid),
            (New-FakeAclRule -Identity $script:SystemSid),
            (New-FakeAclRule -Identity $script:AdminSid)
        )
        $result = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $script:UserSid

        $result.Ok | Should -BeTrue
    }

    It "rejects an ACL where inheritance is still enabled" {
        $acl = New-FakeAcl -Protected $false -Rules @(
            (New-FakeAclRule -Identity $script:UserSid)
        )
        $result = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $script:UserSid

        $result.Ok | Should -BeFalse
        ($result.Problems -join '; ') | Should -Match 'inheritance is not disabled'
    }

    It "rejects an inherited entry even when the flag claims protection" {
        $acl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:UserSid),
            (New-FakeAclRule -Identity $script:OtherSid -Inherited $true)
        )
        $result = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $script:UserSid

        $result.Ok | Should -BeFalse
        ($result.Problems -join '; ') | Should -Match 'inherited entry'
    }

    It "rejects an unexpected principal" {
        $acl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:UserSid),
            (New-FakeAclRule -Identity $script:OtherSid)
        )
        $result = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $script:UserSid

        $result.Ok | Should -BeFalse
        ($result.Problems -join '; ') | Should -Match 'unexpected principal'
    }

    It "requires an allow entry for the current user" {
        $acl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:SystemSid)
        )
        $result = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $script:UserSid

        $result.Ok | Should -BeFalse
        ($result.Problems -join '; ') | Should -Match 'no Allow entry for current user'
    }

    It "rejects a null ACL" {
        $result = Test-WinosSecretAcl -Acl $null -CurrentUserSid $script:UserSid
        $result.Ok | Should -BeFalse
    }
}

Describe "Protect-WinosSecretFile" {
    It "throws when icacls exits non-zero" {
        function icacls {
            $global:LASTEXITCODE = 5
            Write-Output "Access is denied."
        }
        $path = Join-Path $TestDrive ".env"
        'OPENCODE_SERVER_PASSWORD=secret-value' | Set-Content -LiteralPath $path -Encoding utf8

        { Protect-WinosSecretFile -Path $path -UserName 'TEST\user' -CurrentUserSid $script:UserSid } |
            Should -Throw '*icacls failed*'
    }

    It "reads the ACL back and throws when it is still insecure" {
        function icacls {
            $global:LASTEXITCODE = 0
            Write-Output "Successfully processed 1 files."
        }
        function Get-Acl {
            [CmdletBinding()]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test double')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Signature must match the real cmdlet')]
            param([Parameter(Mandatory = $true)][string]$LiteralPath)
            return $script:FakeAcl
        }

        $path = Join-Path $TestDrive ".env-insecure"
        'OPENCODE_SERVER_PASSWORD=do-not-log-me' | Set-Content -LiteralPath $path -Encoding utf8
        $script:FakeAcl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:UserSid),
            (New-FakeAclRule -Identity $script:OtherSid)
        )

        $message = $null
        try {
            Protect-WinosSecretFile -Path $path -UserName 'TEST\user' -CurrentUserSid $script:UserSid
        } catch {
            $message = $_.Exception.Message
        }
        $message | Should -Match 'ACL verification failed'
        $message | Should -Not -Match 'do-not-log-me'
    }

    It "succeeds when icacls exits 0 and the ACL verifies" {
        function icacls {
            $global:LASTEXITCODE = 0
            Write-Output "Successfully processed 1 files."
        }
        function Get-Acl {
            [CmdletBinding()]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test double')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Signature must match the real cmdlet')]
            param([Parameter(Mandatory = $true)][string]$LiteralPath)
            return $script:FakeAcl
        }

        $path = Join-Path $TestDrive ".env-secure"
        'OPENCODE_SERVER_PASSWORD=secret-value' | Set-Content -LiteralPath $path -Encoding utf8
        $script:FakeAcl = New-FakeAcl -Protected $true -Rules @(
            (New-FakeAclRule -Identity $script:UserSid)
        )

        { Protect-WinosSecretFile -Path $path -UserName 'TEST\user' -CurrentUserSid $script:UserSid } |
            Should -Not -Throw
    }

    It "protects a real secret file (Windows only)" -Skip:([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
        $path = Join-Path $TestDrive ".env-real"
        'OPENCODE_SERVER_PASSWORD=secret-value' | Set-Content -LiteralPath $path -Encoding utf8

        Protect-WinosSecretFile -Path $path
        $acl = Get-Acl -LiteralPath $path
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $check = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $sid
        $check.Ok | Should -BeTrue
        ($check.Problems -join '; ') | Should -Be ''
    }
}

Describe "Resolve-WinosServeDataDir" {
    It "uses the same data dir rule as host-paths.ps1" {
        $viaHelper = Resolve-WinosServeDataDir -RepoRoot $script:RepoRoot
        $viaHost = (Get-WinosDataDir -RepoRoot $script:RepoRoot).Path

        $viaHelper | Should -Be $viaHost
    }

    It "prefers the machine store when it exists" {
        $savedUserProfile = $env:USERPROFILE
        $savedHome = $env:HOME
        $tempHome = Join-Path $TestDrive "home-machine-store"
        $machineData = Join-Path (Join-Path (Join-Path $tempHome 'Storage') 'winos') 'data'
        New-Item -ItemType Directory -Path $machineData -Force | Out-Null
        try {
            $env:USERPROFILE = $tempHome
            $env:HOME = $tempHome
            $resolved = Resolve-WinosServeDataDir -RepoRoot $script:RepoRoot
            $resolved | Should -Be $machineData
        } finally {
            if ($null -eq $savedUserProfile) {
                Remove-Item Env:\USERPROFILE -ErrorAction SilentlyContinue
            } else {
                $env:USERPROFILE = $savedUserProfile
            }
            if ($null -eq $savedHome) {
                Remove-Item Env:\HOME -ErrorAction SilentlyContinue
            } else {
                $env:HOME = $savedHome
            }
        }
    }
}

Describe "Get-WinosServeConfigPaths" {
    It "composes the service config paths under the data dir" {
        $dataDir = Join-Path $TestDrive "data-root"
        $paths = Get-WinosServeConfigPaths -DataDir $dataDir -Service "opencode-serve"

        $paths.ConfigDir  | Should -Be (Join-Path $dataDir "opencode-serve")
        $paths.ConfigPath | Should -Be (Join-Path (Join-Path $dataDir "opencode-serve") "config.json")
        $paths.EnvPath    | Should -Be (Join-Path (Join-Path $dataDir "opencode-serve") ".env")
    }
}

Describe "Read-WinosOpenCodeRunnerConfig" {
    It "refuses to start when config.json is missing" {
        $missing = Join-Path $TestDrive "no-such-runner-config.json"
        { Read-WinosOpenCodeRunnerConfig -ConfigPath $missing -EnvPath (Join-Path $TestDrive ".env") } |
            Should -Throw '*config.json not found*'
    }

    It "refuses to start when no password is available" {
        $saved = $env:OPENCODE_SERVER_PASSWORD
        try {
            Remove-Item Env:\OPENCODE_SERVER_PASSWORD -ErrorAction SilentlyContinue
            $dir = Join-Path $TestDrive "no-password"
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $cfg = Join-Path $dir "config.json"
            $envFile = Join-Path $dir ".env"
            @{ hostname = '0.0.0.0'; port = 4096; username = 'opencode'; opencode = 'C:\fake\opencode.exe' } |
                ConvertTo-Json | Set-Content -LiteralPath $cfg -Encoding utf8

            { Read-WinosOpenCodeRunnerConfig -ConfigPath $cfg -EnvPath $envFile } |
                Should -Throw '*OPENCODE_SERVER_PASSWORD is missing*'
        } finally {
            if ($null -eq $saved) {
                Remove-Item Env:\OPENCODE_SERVER_PASSWORD -ErrorAction SilentlyContinue
            } else {
                $env:OPENCODE_SERVER_PASSWORD = $saved
            }
        }
    }

    It "reads defaults and password from .env" {
        $saved = $env:OPENCODE_SERVER_PASSWORD
        try {
            Remove-Item Env:\OPENCODE_SERVER_PASSWORD -ErrorAction SilentlyContinue
            $dir = Join-Path $TestDrive "env-password"
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $cfg = Join-Path $dir "config.json"
            $envFile = Join-Path $dir ".env"
            @{ username = 'opencode'; opencode = 'C:\fake\opencode.exe' } |
                ConvertTo-Json | Set-Content -LiteralPath $cfg -Encoding utf8
            'OPENCODE_SERVER_PASSWORD=s3cret' | Set-Content -LiteralPath $envFile -Encoding utf8

            $settings = Read-WinosOpenCodeRunnerConfig -ConfigPath $cfg -EnvPath $envFile
            $settings.Hostname | Should -Be '0.0.0.0'
            $settings.Port | Should -Be 4096
            $settings.Username | Should -Be 'opencode'
            $settings.OpenCode | Should -Be 'C:\fake\opencode.exe'
            $settings.Password | Should -Be 's3cret'
        } finally {
            if ($null -eq $saved) {
                Remove-Item Env:\OPENCODE_SERVER_PASSWORD -ErrorAction SilentlyContinue
            } else {
                $env:OPENCODE_SERVER_PASSWORD = $saved
            }
        }
    }

    It "lets the environment variable win over .env and reads custom config values" {
        $saved = $env:OPENCODE_SERVER_PASSWORD
        try {
            $env:OPENCODE_SERVER_PASSWORD = 'from-env'
            $dir = Join-Path $TestDrive "env-var-password"
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $cfg = Join-Path $dir "config.json"
            $envFile = Join-Path $dir ".env"
            @{ hostname = '127.0.0.1'; port = 5000; username = 'custom'; opencode = 'C:\tools\opencode.exe' } |
                ConvertTo-Json | Set-Content -LiteralPath $cfg -Encoding utf8
            'OPENCODE_SERVER_PASSWORD=from-file' | Set-Content -LiteralPath $envFile -Encoding utf8

            $settings = Read-WinosOpenCodeRunnerConfig -ConfigPath $cfg -EnvPath $envFile
            $settings.Password | Should -Be 'from-env'
            $settings.Hostname | Should -Be '127.0.0.1'
            $settings.Port | Should -Be 5000
            $settings.Username | Should -Be 'custom'
            $settings.OpenCode | Should -Be 'C:\tools\opencode.exe'
        } finally {
            if ($null -eq $saved) {
                Remove-Item Env:\OPENCODE_SERVER_PASSWORD -ErrorAction SilentlyContinue
            } else {
                $env:OPENCODE_SERVER_PASSWORD = $saved
            }
        }
    }

    It "reports malformed config.json clearly" {
        $dir = Join-Path $TestDrive "bad-config"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $cfg = Join-Path $dir "config.json"
        '{ not json' | Set-Content -LiteralPath $cfg -Encoding utf8

        { Read-WinosOpenCodeRunnerConfig -ConfigPath $cfg -EnvPath (Join-Path $dir ".env") } |
            Should -Throw '*config.json is unreadable*'
    }
}

Describe "Read-WinosHerdrRunnerConfig" {
    It "refuses to start when config.json is missing" {
        $missing = Join-Path $TestDrive "no-such-herdr-config.json"
        { Read-WinosHerdrRunnerConfig -ConfigPath $missing } |
            Should -Throw '*config.json not found*'
    }

    It "reads the herdr path and respects allowUnelevatedClients=false" {
        $dir = Join-Path $TestDrive "herdr-config"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $cfg = Join-Path $dir "config.json"
        @{ herdr = 'C:\tools\herdr.exe'; allowUnelevatedClients = $false } |
            ConvertTo-Json | Set-Content -LiteralPath $cfg -Encoding utf8

        $settings = Read-WinosHerdrRunnerConfig -ConfigPath $cfg
        $settings.Herdr | Should -Be 'C:\tools\herdr.exe'
        $settings.AllowUnelevatedClients | Should -BeFalse
    }

    It "defaults allowUnelevatedClients to true when the field is absent" {
        $dir = Join-Path $TestDrive "herdr-defaults"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $cfg = Join-Path $dir "config.json"
        @{ herdr = 'C:\tools\herdr.exe' } |
            ConvertTo-Json | Set-Content -LiteralPath $cfg -Encoding utf8

        $settings = Read-WinosHerdrRunnerConfig -ConfigPath $cfg
        $settings.AllowUnelevatedClients | Should -BeTrue
    }
}

Describe "Get-WinosServeProcess" {
    It "filters Win32_Process rows by command line using the CIM helper" {
        $script:GetProcessCalled = $false
        function Get-CimInstance {
            [CmdletBinding()]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test double')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Signature must match the real cmdlet')]
            param([string]$ClassName, [string]$Filter)
            return @(
                [PSCustomObject]@{ ProcessId = 101; CommandLine = 'opencode serve --hostname 0.0.0.0' }
                [PSCustomObject]@{ ProcessId = 102; CommandLine = 'opencode --help' }
            )
        }
        function Get-Process {
            [CmdletBinding()]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test double')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Signature must match the real cmdlet')]
            param([string]$Name)
            $script:GetProcessCalled = $true
            return @()
        }

        $procs = @(Get-WinosServeProcess -Name 'opencode' -CommandLinePattern 'serve')
        $procs.Count | Should -Be 1
        $procs[0].Id | Should -Be 101
        $script:GetProcessCalled | Should -BeFalse
    }

    It "falls back to Get-Process when Get-CimInstance fails" {
        function Get-CimInstance {
            [CmdletBinding()]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test double')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Signature must match the real cmdlet')]
            param([string]$ClassName, [string]$Filter)
            throw 'CIM is not available'
        }
        function Get-Process {
            [CmdletBinding()]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test double')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Signature must match the real cmdlet')]
            param([string]$Name)
            return @(
                [PSCustomObject]@{ Id = 201; CommandLine = 'opencode serve --port 4096' }
                [PSCustomObject]@{ Id = 202 }
            )
        }

        $procs = @(Get-WinosServeProcess -Name 'opencode' -CommandLinePattern 'serve')
        $procs.Count | Should -Be 1
        $procs[0].Id | Should -Be 201
    }
}

Describe "opencode-serve setup ACL failure" {
    It "exits non-zero, removes the new .env and does not register the task" {
        $dir = Join-Path $TestDrive ("setup-acl-" + [guid]::NewGuid().ToString('N'))
        $storage = Join-Path $dir "Storage"
        $dataDir = Join-Path $dir "data"
        New-Item -ItemType Directory -Path $storage -Force | Out-Null
        New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
        $marker = Join-Path $dir "registered.txt"
        $wrapperPath = Join-Path $dir "wrapper.ps1"

        $wrapper = @'
$Storage = $env:WINOS_ACL_STORAGE
$data = $env:WINOS_ACL_DATA
Remove-Item Env:\OPENCODE_SERVER_PASSWORD -ErrorAction SilentlyContinue
function Get-Command {
    [CmdletBinding()]
    param([Parameter(Position = 0)][string]$Name)
    [pscustomobject]@{ Source = 'C:\fake\opencode.exe' }
}
function Read-Host {
    [CmdletBinding()]
    param([string]$Prompt)
    'test-password'
}
function icacls {
    $global:LASTEXITCODE = 5
    Write-Output 'Access is denied.'
}
function New-ScheduledTaskAction { [pscustomobject]@{} }
function New-ScheduledTaskTrigger { [pscustomobject]@{} }
function New-ScheduledTaskSettingsSet { [pscustomobject]@{} }
function Register-ScheduledTask {
    [CmdletBinding()]
    param([string]$TaskName, $Action, $Trigger, $Settings, [string]$User, [switch]$Force, $RunLevel)
    Set-Content -LiteralPath $env:WINOS_ACL_MARKER -Value 'registered'
}
function Start-ScheduledTask {
    [CmdletBinding()]
    param([string]$TaskName)
    Set-Content -LiteralPath $env:WINOS_ACL_MARKER -Value 'started'
}
. $env:WINOS_ACL_SCRIPT -action setup
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@
        Set-Content -LiteralPath $wrapperPath -Value $wrapper -Encoding utf8

        $names = @('WINOS_ACL_SCRIPT', 'WINOS_ACL_STORAGE', 'WINOS_ACL_DATA', 'WINOS_ACL_MARKER')
        $saved = @{}
        foreach ($name in $names) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }
        try {
            [Environment]::SetEnvironmentVariable('WINOS_ACL_SCRIPT', $script:OpenCodeServeModule, 'Process')
            [Environment]::SetEnvironmentVariable('WINOS_ACL_STORAGE', $storage, 'Process')
            [Environment]::SetEnvironmentVariable('WINOS_ACL_DATA', $dataDir, 'Process')
            [Environment]::SetEnvironmentVariable('WINOS_ACL_MARKER', $marker, 'Process')
            $output = & $script:PsExe -NoProfile -ExecutionPolicy Bypass -File $wrapperPath 2>&1
            $code = $LASTEXITCODE
        } finally {
            foreach ($name in $names) {
                [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
            }
        }
        $text = (($output | ForEach-Object { [string]$_ }) -join "`n")

        $code | Should -Not -Be 0
        $text | Should -Match 'Failed to secure'
        $text | Should -Not -Match 'installed and starting|service installed'
        Test-Path -LiteralPath $marker | Should -BeFalse
        Test-Path -LiteralPath (Join-Path (Join-Path $dataDir "opencode-serve") ".env") | Should -BeFalse
    }
}
