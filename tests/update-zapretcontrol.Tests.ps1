BeforeAll {
    # scripts/update-zapretcontrol.ps1 is the only writer of
    # bucket/zapretcontrol{,6}.json. It talks to the GitHub API in CI, so every
    # test here feeds it a local release fixture through -ReleaseJson: no test
    # touches the network. What is pinned is the mapping the whole design rests
    # on -- version from the release TAG, url and hash from the asset the
    # manifest already pins -- plus the two failures that must never write a
    # manifest: an asset missing from the release, and a release without a
    # digest when downloading is disabled.
    $script:RepoRoot = Resolve-Path (Join-Path $PSScriptRoot '..')
    $script:Updater = Join-Path $script:RepoRoot 'scripts/update-zapretcontrol.ps1'
    # The running interpreter, so the path is right on Windows (pwsh.exe) and
    # on Linux (pwsh) alike.
    $script:Pwsh = (Get-Process -Id $PID).Path

    function New-FixtureManifest {
        param(
            [Parameter(Mandatory)][string]$Path,
            [string]$Version = '1.0.0',
            [string]$Tag = 'v1.0.0',
            [string]$Asset = 'ZapretControl-8.0.zip',
            [string]$Hash = ('a' * 64)
        )
        $document = [ordered]@{
            version      = $Version
            description  = 'fixture'
            homepage     = 'https://github.com/Virenbar/ZapretControl'
            license      = 'MIT'
            architecture = [ordered]@{
                '64bit' = [ordered]@{
                    url  = "https://github.com/Virenbar/ZapretControl/releases/download/$Tag/$Asset"
                    hash = $Hash
                }
            }
            extract_dir  = 'ZapretControl(net8.0-windows)'
            bin          = 'ZapretControl.exe'
            autoupdate   = [ordered]@{
                architecture = [ordered]@{
                    '64bit' = [ordered]@{
                        url = "https://github.com/Virenbar/ZapretControl/releases/download/v`$version/$Asset"
                    }
                }
            }
        }
        ConvertTo-Json -InputObject $document -Depth 10 |
            Set-Content -LiteralPath $Path -Encoding utf8
    }

    function New-FixtureRelease {
        param(
            [Parameter(Mandatory)][string]$Path,
            [Parameter(Mandatory)][object[]]$Releases
        )
        $json = ConvertTo-Json -InputObject @($Releases) -Depth 10
        # ConvertTo-Json serialises a one-element array as a bare object on
        # Windows PowerShell; the API returns a list, and the script must cope
        # with a list of one, so keep the brackets.
        if (-not $json.TrimStart().StartsWith('[')) { $json = "[$json]" }
        Set-Content -LiteralPath $Path -Value $json -Encoding utf8
    }

    function New-FixtureReleaseObject {
        param(
            [string]$Tag = 'v2.0.0',
            [switch]$Draft,
            [switch]$Prerelease,
            [object[]]$Assets = @()
        )
        [ordered]@{
            tag_name   = $Tag
            draft      = [bool]$Draft
            prerelease = [bool]$Prerelease
            assets     = @($Assets)
        }
    }

    function New-FixtureAsset {
        param(
            [Parameter(Mandatory)][string]$Name,
            [string]$Digest = '',
            [string]$Tag = 'v2.0.0'
        )
        $asset = [ordered]@{
            name                 = $Name
            browser_download_url = "https://github.com/Virenbar/ZapretControl/releases/download/$Tag/$Name"
        }
        # The API reports the digest as "sha256:<hex>"; the script accepts only
        # that form (anything else means it has no verified digest to use).
        if ($Digest) { $asset['digest'] = "sha256:$Digest" }
        $asset
    }

    function Invoke-Updater {
        param(
            [Parameter(Mandatory)][string[]]$Manifests,
            [Parameter(Mandatory)][string]$ReleaseFile,
            [string[]]$Extra = @()
        )
        $cliArgs = @('-NoProfile', '-File', $script:Updater,
            '-ManifestPath', ($Manifests -join ','),
            '-ReleaseJson', $ReleaseFile)
        $cliArgs += $Extra
        $output = & $script:Pwsh @cliArgs 2>&1 | Out-String
        [pscustomobject]@{ Output = $output; ExitCode = $LASTEXITCODE }
    }

    function Read-Manifest {
        param([Parameter(Mandatory)][string]$Path)
        Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    }
}

Describe 'update-zapretcontrol.ps1' {
    BeforeEach {
        $script:Manifest8 = Join-Path $TestDrive 'zapretcontrol.json'
        $script:Manifest6 = Join-Path $TestDrive 'zapretcontrol6.json'
        $script:ReleaseFile = Join-Path $TestDrive 'releases.json'
        New-FixtureManifest -Path $script:Manifest8 -Asset 'ZapretControl-8.0.zip' -Hash ('1' * 64)
        New-FixtureManifest -Path $script:Manifest6 -Asset 'ZapretControl-6.0.zip' -Hash ('2' * 64)
    }

    It 'takes the version from the tag and url/hash from that asset' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag 'v2.0.0' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('a' * 64)),
                    (New-FixtureAsset -Name 'ZapretControl-6.0.zip' -Digest ('b' * 64))
                ))
        )

        $result = Invoke-Updater -Manifests @($script:Manifest8) -ReleaseFile $script:ReleaseFile
        $result.ExitCode | Should -Be 0 -Because $result.Output

        $document = Read-Manifest -Path $script:Manifest8
        $document.version | Should -Be '2.0.0'
        $document.architecture.'64bit'.url |
            Should -Be 'https://github.com/Virenbar/ZapretControl/releases/download/v2.0.0/ZapretControl-8.0.zip'
        $document.architecture.'64bit'.hash | Should -Be ('a' * 64)
        $document.autoupdate.architecture.'64bit'.url |
            Should -Be 'https://github.com/Virenbar/ZapretControl/releases/download/v$version/ZapretControl-8.0.zip'
    }

    It 'pins each manifest to its own asset of one release' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag 'v2.0.0' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('a' * 64)),
                    (New-FixtureAsset -Name 'ZapretControl-6.0.zip' -Digest ('b' * 64))
                ))
        )

        $result = Invoke-Updater -Manifests @($script:Manifest8, $script:Manifest6) -ReleaseFile $script:ReleaseFile
        $result.ExitCode | Should -Be 0 -Because $result.Output

        $eight = Read-Manifest -Path $script:Manifest8
        $six = Read-Manifest -Path $script:Manifest6
        $eight.architecture.'64bit'.url | Should -BeLike '*ZapretControl-8.0.zip'
        $six.architecture.'64bit'.url | Should -BeLike '*ZapretControl-6.0.zip'
        $eight.version | Should -Be '2.0.0'
        $six.version | Should -Be '2.0.0'
        $eight.architecture.'64bit'.hash | Should -Be ('a' * 64)
        $six.architecture.'64bit'.hash | Should -Be ('b' * 64)
    }

    It 'accepts a tag without a v prefix and keeps the template versioned' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag '3.1.4' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('c' * 64) -Tag '3.1.4')
                ))
        )

        $result = Invoke-Updater -Manifests @($script:Manifest8) -ReleaseFile $script:ReleaseFile
        $result.ExitCode | Should -Be 0 -Because $result.Output

        $document = Read-Manifest -Path $script:Manifest8
        $document.version | Should -Be '3.1.4'
        $document.autoupdate.architecture.'64bit'.url |
            Should -Be 'https://github.com/Virenbar/ZapretControl/releases/download/$version/ZapretControl-8.0.zip'
    }

    It 'skips rolling, draft and prerelease tags above the real release' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag 'latest' -Assets @()),
            (New-FixtureReleaseObject -Tag 'v9.0.0' -Draft -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('d' * 64) -Tag 'v9.0.0')
                )),
            (New-FixtureReleaseObject -Tag 'v8.0.0' -Prerelease -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('e' * 64) -Tag 'v8.0.0')
                )),
            (New-FixtureReleaseObject -Tag 'v2.0.0' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('f' * 64))
                ))
        )

        $result = Invoke-Updater -Manifests @($script:Manifest8) -ReleaseFile $script:ReleaseFile
        $result.ExitCode | Should -Be 0 -Because $result.Output

        $document = Read-Manifest -Path $script:Manifest8
        $document.version | Should -Be '2.0.0'
        $document.architecture.'64bit'.hash | Should -Be ('f' * 64)
    }

    It 'fails loudly, and writes nothing, when the release has no digest' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag 'v2.0.0' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip')
                ))
        )
        $before = Get-Content -LiteralPath $script:Manifest8 -Raw

        $result = Invoke-Updater -Manifests @($script:Manifest8) -ReleaseFile $script:ReleaseFile `
            -Extra @('-NoDownloadHash')

        $result.ExitCode | Should -Not -Be 0
        ($result.Output -replace '\s+', ' ') | Should -BeLike '*no sha256 digest*'
        Get-Content -LiteralPath $script:Manifest8 -Raw | Should -Be $before
    }

    It 'fails loudly, and writes nothing, when the asset is not in the release' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag 'v2.0.0' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('a' * 64))
                ))
        )
        $before = Get-Content -LiteralPath $script:Manifest6 -Raw

        $result = Invoke-Updater -Manifests @($script:Manifest6) -ReleaseFile $script:ReleaseFile

        $result.ExitCode | Should -Not -Be 0
        # The error renderer wraps long exception lines with a " | " marker, so match
        # the two halves rather than one contiguous phrase.
        ($result.Output -replace '\s+', ' ') |
            Should -BeLike '*has no asset*ZapretControl-6.0.zip*'
        Get-Content -LiteralPath $script:Manifest6 -Raw | Should -Be $before
    }

    It '-WhatIf reports the update without touching the manifest' {
        New-FixtureRelease -Path $script:ReleaseFile -Releases @(
            (New-FixtureReleaseObject -Tag 'v2.0.0' -Assets @(
                    (New-FixtureAsset -Name 'ZapretControl-8.0.zip' -Digest ('a' * 64))
                ))
        )
        $before = Get-Content -LiteralPath $script:Manifest8 -Raw

        $result = Invoke-Updater -Manifests @($script:Manifest8) -ReleaseFile $script:ReleaseFile `
            -Extra @('-WhatIf')

        $result.ExitCode | Should -Be 0 -Because $result.Output
        $result.Output | Should -BeLike '*would update*'
        Get-Content -LiteralPath $script:Manifest8 -Raw | Should -Be $before
    }
}
