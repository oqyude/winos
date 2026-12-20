# Serve.ps1 -- shared helpers for the scheduled-task services
# (opencode-serve and herdr-serve).
#
# Kept here so the modules and their runners use one rule for the data
# directory, one shape for the service paths, and one place where the ACL of
# a secret file is verified. Nothing in this file touches the network.

# ConvertTo-WinosSidString -- turn a security principal reference into its SID
# string. Accepts a SID, an NTAccount or a plain string (used by tests).
function ConvertTo-WinosSidString {
    param($Identity)

    if ($null -eq $Identity) { return '' }
    if ($Identity -is [string]) { return $Identity }
    if ($Identity -is [System.Security.Principal.SecurityIdentifier]) { return $Identity.Value }
    try {
        $translated = $Identity.Translate([System.Security.Principal.SecurityIdentifier])
        if ($translated) { return $translated.Value }
    } catch {
        return $Identity.ToString()
    }
    return $Identity.ToString()
}

# Test-WinosSecretAcl -- verify the ACL read back from a secret file.
#
# The file must not inherit anything and the only principals allowed are the
# current user, SYSTEM and Administrators. SYSTEM/Administrators are permitted
# if they are present; they are not required. In addition the current user
# must have at least one Allow entry.
function Test-WinosSecretAcl {
    param(
        [AllowNull()]
        $Acl,
        [Parameter(Mandatory = $true)][string]$CurrentUserSid,
        [string[]]$AllowedSids = @('S-1-5-18', 'S-1-5-32-544')
    )

    $problems = @()
    if ($null -eq $Acl) {
        return [PSCustomObject]@{ Ok = $false; Problems = @('ACL is null') }
    }

    $protected = $Acl.PSObject.Properties['AreAccessRulesProtected']
    if (-not $protected -or -not [bool]$protected.Value) {
        $problems += 'inheritance is not disabled (AreAccessRulesProtected is false)'
    }

    $allowed = @()
    foreach ($sid in @($AllowedSids)) {
        if ($sid) { $allowed += [string]$sid }
    }
    if ($CurrentUserSid) { $allowed += [string]$CurrentUserSid }
    $allowed = @($allowed | Select-Object -Unique)

    $userHasAllow = $false
    $rules = @()
    if ($Acl.PSObject.Properties['Access']) { $rules = @($Acl.Access) }
    foreach ($rule in $rules) {
        if ($null -eq $rule) { continue }
        if ($rule.PSObject.Properties['IsInherited'] -and [bool]$rule.IsInherited) {
            $problems += "inherited entry for $($rule.IdentityReference)"
            continue
        }
        $sid = ConvertTo-WinosSidString -Identity $rule.IdentityReference
        $type = ''
        if ($rule.PSObject.Properties['AccessControlType']) { $type = [string]$rule.AccessControlType }
        if ($allowed -notcontains $sid) {
            $problems += "unexpected principal '$($rule.IdentityReference)' ($sid)"
            continue
        }
        if ($CurrentUserSid -and $sid -eq $CurrentUserSid -and $type -eq 'Allow') {
            $userHasAllow = $true
        }
    }

    if (-not $userHasAllow) {
        $problems += "no Allow entry for current user ($CurrentUserSid)"
    }

    return [PSCustomObject]@{ Ok = ($problems.Count -eq 0); Problems = $problems }
}

# Protect-WinosSecretFile -- restrict a secret file to the current user read
# only and verify the result.
#
# icacls removes inheritance and grants the current user read access. Its
# exit code is checked (an ignored icacls failure used to leave the password
# file with inherited permissions while setup reported success), then the ACL
# is read back with Get-Acl and verified by Test-WinosSecretAcl. The file
# contents are never included in errors.
function Protect-WinosSecretFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$UserName,
        [string]$CurrentUserSid
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Secret file not found: '$Path'"
    }

    if (-not $UserName -or -not $CurrentUserSid) {
        try {
            $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
            if (-not $UserName) { $UserName = $identity.Name }
            if (-not $CurrentUserSid) { $CurrentUserSid = $identity.User.Value }
        } catch {
            throw "Cannot determine the current Windows user for ACL verification: $($_.Exception.Message)"
        }
    }

    $icaclsOutput = @()
    $exitCode = $null
    try {
        $icaclsOutput = @(& icacls $Path /inheritance:r /grant "${UserName}:R" 2>&1)
        $exitCode = $LASTEXITCODE
    } catch {
        throw "icacls could not be executed for '$Path': $($_.Exception.Message)"
    }
    if ($exitCode -ne 0) {
        throw "icacls failed for '$Path' (exit code $exitCode): $($icaclsOutput -join ' ')"
    }

    try {
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    } catch {
        throw "Could not read ACL of '$Path' after icacls: $($_.Exception.Message)"
    }

    $check = Test-WinosSecretAcl -Acl $acl -CurrentUserSid $CurrentUserSid
    if (-not $check.Ok) {
        throw "ACL verification failed for '$Path': $($check.Problems -join '; ')"
    }
}

# Resolve-WinosServeDataDir -- resolve the data directory using host-paths.ps1.
#
# This is the same rule src/vars.ps1 uses (machine store first, repository
# data otherwise). RepoRoot is derived from the location of this file unless
# the caller passes it explicitly.
function Resolve-WinosServeDataDir {
    param([string]$RepoRoot)

    if (-not $RepoRoot) {
        $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
    }
    $hostPathsFile = Join-Path (Join-Path $RepoRoot 'src') 'host-paths.ps1'
    if (-not (Test-Path -LiteralPath $hostPathsFile)) {
        throw "host-paths.ps1 not found under repository root '$RepoRoot'"
    }
    . $hostPathsFile
    $resolved = Resolve-WinosHostPaths -RepoRoot $RepoRoot -Quiet
    return $resolved.dataDir
}

# Get-WinosServeConfigPaths -- the config directory, config.json and .env
# paths for a service under the resolved data directory.
function Get-WinosServeConfigPaths {
    param(
        [Parameter(Mandatory = $true)][string]$DataDir,
        [Parameter(Mandatory = $true)][string]$Service
    )

    $configDir = Join-Path $DataDir $Service
    return [PSCustomObject]@{
        ConfigDir  = $configDir
        ConfigPath = (Join-Path $configDir 'config.json')
        EnvPath    = (Join-Path $configDir '.env')
    }
}

# Read-WinosOpenCodeRunnerConfig -- read and validate what the opencode
# runner needs before starting the server.
#
# Refuses to fall back to defaults: a missing config.json or a missing
# password must fail loudly instead of starting an unauthenticated server on
# 0.0.0.0:4096.
function Read-WinosOpenCodeRunnerConfig {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [string]$EnvPath
    )

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "config.json not found: '$ConfigPath'. Run 'winos opencode-serve setup' first."
    }
    try {
        $rawConfig = Get-Content -LiteralPath $ConfigPath -Raw -ErrorAction Stop
        $config = $rawConfig | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "config.json is unreadable: '$ConfigPath': $($_.Exception.Message)"
    }
    if ($null -eq $config) {
        throw "config.json is empty: '$ConfigPath'"
    }

    $password = $env:OPENCODE_SERVER_PASSWORD
    if (-not $password -and $EnvPath -and (Test-Path -LiteralPath $EnvPath)) {
        try {
            $lines = @(Get-Content -LiteralPath $EnvPath -ErrorAction Stop)
        } catch {
            throw "Password file is unreadable: '$EnvPath': $($_.Exception.Message)"
        }
        foreach ($line in $lines) {
            $found = [regex]::Match([string]$line, '^\s*OPENCODE_SERVER_PASSWORD=(.*)$')
            if ($found.Success) {
                $password = $found.Groups[1].Value.Trim()
                break
            }
        }
    }
    if (-not $password) {
        throw "OPENCODE_SERVER_PASSWORD is missing (no environment variable and no password in '$EnvPath'). Refusing to start opencode serve without authentication."
    }

    $hostname = '0.0.0.0'
    if ($config.PSObject.Properties['hostname'] -and $config.hostname) {
        $hostname = [string]$config.hostname
    }
    $port = 4096
    if ($config.PSObject.Properties['port'] -and $config.port) {
        $port = [int]$config.port
    }
    $username = ''
    if ($config.PSObject.Properties['username'] -and $config.username) {
        $username = [string]$config.username
    }
    $opencode = 'opencode'
    if ($config.PSObject.Properties['opencode'] -and $config.opencode) {
        $opencode = [string]$config.opencode
    }

    return [PSCustomObject]@{
        Hostname = $hostname
        Port     = $port
        Username = $username
        OpenCode = $opencode
        Password = [string]$password
    }
}

# Read-WinosHerdrRunnerConfig -- read and validate the herdr runner config.
function Read-WinosHerdrRunnerConfig {
    param([Parameter(Mandatory = $true)][string]$ConfigPath)

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "config.json not found: '$ConfigPath'. Run 'winos herdr-serve setup' first."
    }
    try {
        $rawConfig = Get-Content -LiteralPath $ConfigPath -Raw -ErrorAction Stop
        $config = $rawConfig | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "config.json is unreadable: '$ConfigPath': $($_.Exception.Message)"
    }
    if ($null -eq $config) {
        throw "config.json is empty: '$ConfigPath'"
    }

    $herdr = 'herdr'
    if ($config.PSObject.Properties['herdr'] -and $config.herdr) {
        $herdr = [string]$config.herdr
    }
    $allowUnelevated = $true
    if ($config.PSObject.Properties['allowUnelevatedClients'] -and
        $null -ne $config.allowUnelevatedClients) {
        $allowUnelevated = [bool]$config.allowUnelevatedClients
    }

    return [PSCustomObject]@{
        Herdr                  = $herdr
        AllowUnelevatedClients = $allowUnelevated
    }
}

# Get-WinosServeProcess -- find running processes by name and command line.
#
# Get-CimInstance Win32_Process works in both Windows PowerShell 5.1 and
# PowerShell 7 (System.Diagnostics.Process.CommandLine is missing under 5.1,
# where the old Get-Process filter silently matched nothing). Falls back to
# Get-Process when CIM is unavailable or fails.
function Get-WinosServeProcess {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$CommandLinePattern = ''
    )

    $result = @()
    $hasCim = $false
    try {
        if (Get-Command -Name 'Get-CimInstance' -ErrorAction SilentlyContinue) {
            $hasCim = $true
        }
    } catch {
        $hasCim = $false
    }

    if ($hasCim) {
        try {
            $escaped = $Name.Replace("'", "''")
            $cimProcesses = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='$escaped.exe'" -ErrorAction Stop)
            foreach ($p in $cimProcesses) {
                $cmd = ''
                if ($p.PSObject.Properties['CommandLine'] -and $null -ne $p.CommandLine) {
                    $cmd = [string]$p.CommandLine
                }
                if (-not $CommandLinePattern -or $cmd -match $CommandLinePattern) {
                    $result += [PSCustomObject]@{
                        Id          = [int]$p.ProcessId
                        CommandLine = $cmd
                    }
                }
            }
            return $result
        } catch {
            Write-Verbose "Get-CimInstance failed, falling back to Get-Process: $($_.Exception.Message)"
        }
    }

    foreach ($p in @(Get-Process -Name $Name -ErrorAction SilentlyContinue)) {
        $cmd = ''
        $prop = $p.PSObject.Properties['CommandLine']
        if ($prop -and $null -ne $prop.Value) {
            $cmd = [string]$prop.Value
        }
        if (-not $CommandLinePattern -or $cmd -match $CommandLinePattern) {
            $result += [PSCustomObject]@{
                Id          = [int]$p.Id
                CommandLine = $cmd
            }
        }
    }
    return $result
}
