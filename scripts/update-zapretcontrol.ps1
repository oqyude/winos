<#
.SYNOPSIS
    Updates bucket/zapretcontrol.json and bucket/zapretcontrol6.json from the
    latest Virenbar/ZapretControl GitHub release.

.DESCRIPTION
    The two manifests point at DIFFERENT assets of the SAME release:
      zapretcontrol.json  -> ZapretControl-8.0.zip  (.NET 8, extract_dir
                             ZapretControl(net8.0-windows))
      zapretcontrol6.json -> ZapretControl-6.0.zip  (.NET 6, extract_dir
                             ZapretControl(net6.0-windows))
    Both carried version "1.6.3" while their URL spelled "ZapretControl-8.0.zip"
    / "ZapretControl-6.0.zip": the vendor's release TAG (v1.6.3) and the asset
    FILENAME (8.0/6.0) are different numbering schemes, which is why the generic
    `autoupdate` path never led them. This script derives each field from one
    source, the release itself:

      version  <- the release TAG, minus its leading "v"      (v2.0.0 -> 2.0.0)
      url      <- that asset's browser_download_url
      hash     <- that asset's `digest` ("sha256:<hex>"), the value GitHub
                  computes over the bytes it serves (same source as
                  scripts/check-hashes.sh). Only when the API reports no digest
                  does it fall back to downloading the asset and hashing it.

    The asset name is read from the manifest's CURRENT url (so each file keeps
    its own 8.0/6.0 asset); -AssetName overrides it for a single manifest when
    the vendor renames an asset and the manifest has to be re-pointed by hand
    once. `autoupdate.architecture.64bit.url` is rewritten to the new tag as a
    `$version` template, so Scoop's own checkver keeps matching the same asset.

    Nothing else in the manifests (description, extract_dir, bin, persist,
    shortcuts) is touched: those are tied to the asset, not to the version.

.PARAMETER ManifestPath
    One or more manifests to update. Defaults to both bucket/zapretcontrol.json
    and bucket/zapretcontrol6.json. Positional, alias -Manifest. On the command
    line `-ManifestPath a.json,b.json` is accepted too: `pwsh -File` passes the
    comma form as one string, and it is split here.

.PARAMETER AssetName
    Release asset to pin (e.g. ZapretControl-8.0.zip). Defaults to the filename
    of each manifest's current url -- normally the right thing.

.PARAMETER ReleaseJson
    Read the release list from this local file instead of calling the GitHub
    API. Exists so the updater can be tested offline against fixtures; CI calls
    the API.

.PARAMETER Repository
    GitHub repository of the release. Defaults to Virenbar/ZapretControl.

.PARAMETER ApiBase
    GitHub API base. Defaults to https://api.github.com; GH_API_TOKEN lifts the
    60 req/h unauthenticated limit when the runner provides it.

.PARAMETER NoDownloadHash
    Never download the asset to compute a hash. Fails instead, so a manifest
    can never be written with a hash the script did not verify.

.EXAMPLE
    .\scripts\update-zapretcontrol.ps1
    .\scripts\update-zapretcontrol.ps1 -WhatIf
    .\scripts\update-zapretcontrol.ps1 bucket/zapretcontrol6.json
    .\scripts\update-zapretcontrol.ps1 -ManifestPath bucket/zapretcontrol.json,bucket/zapretcontrol6.json

.NOTES
    Designed for Gitea Actions (host runner, pwsh) and for local runs; no jq.
    Writes changed/version outputs to $env:GITEA_OUTPUT (Gitea) or
    $env:GITHUB_OUTPUT (GitHub) when present.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [Alias('Manifest')]
    [string[]]$ManifestPath,

    [string]$AssetName,

    [string]$ReleaseJson,

    [string]$Repository = 'Virenbar/ZapretControl',

    [string]$ApiBase = 'https://api.github.com',

    [switch]$NoDownloadHash
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# $PSScriptRoot can be empty in the param() block when invoked via -File with a
# relative path (PowerShell 5.1), so resolve the defaults here instead.
if (-not $ManifestPath) {
    $scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Get-Location }
    $ManifestPath = @(
        (Join-Path $scriptRoot '..\bucket\zapretcontrol.json'),
        (Join-Path $scriptRoot '..\bucket\zapretcontrol6.json')
    )
}
else {
    # `pwsh -File ... -ManifestPath a.json,b.json` hands the comma form over as
    # ONE string -- -File mode does not build a PowerShell array. Split it here
    # so both the CLI form and a real array (dot-sourced or inline) work.
    $ManifestPath = @(
        $ManifestPath |
            ForEach-Object { $_ -split ',' } |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ }
    )
}

function Set-OutputValue {
    param(
        [Parameter(Mandatory)]
        [string]$Name,
        [Parameter(Mandatory)]
        [string]$Value
    )
    # Honour whichever output file the runner exposes. Gitea Actions sets
    # GITEA_OUTPUT; GitHub Actions sets GITHUB_OUTPUT. Writing to either is a
    # no-op when unset, so this stays portable across CI hosts.
    $outputFile = $env:GITEA_OUTPUT
    if (-not $outputFile) { $outputFile = $env:GITHUB_OUTPUT }
    if ($outputFile) {
        "$Name=$Value" | Out-File -FilePath $outputFile -Append -Encoding ascii
    }
}

# Strict mode throws on a missing property; a release or asset that predates a
# field must read as $null, not abort the walk.
function Get-PropertyValue {
    param(
        $Object,
        [Parameter(Mandatory)]
        [string]$Name
    )
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

# Exact, literal replacement of a field value; the uniqueness check is the
# safety belt -- a reformatted manifest must fail loudly instead of being
# half-rewritten.
function Replace-Exact {
    param(
        [Parameter(Mandatory)]
        [string]$Text,
        [Parameter(Mandatory)]
        [string]$Old,
        [Parameter(Mandatory)]
        [string]$New,
        [Parameter(Mandatory)]
        [string]$What
    )
    $count = [regex]::Matches($Text, [regex]::Escape($Old)).Count
    if ($count -ne 1) {
        throw "Expected exactly one $What occurrence in the manifest, found $count. Nothing was written."
    }
    return $Text.Replace($Old, $New)
}

function Get-ManifestFact {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Manifest not found: $Path"
    }
    $text = [System.IO.File]::ReadAllText($Path)
    $document = $text | ConvertFrom-Json
    $architectures = Get-PropertyValue $document 'architecture'
    $entry = Get-PropertyValue $architectures '64bit'
    if ($null -eq $entry) {
        throw "$Path has no architecture.64bit section; this updater only knows the 64bit-per-manifest layout."
    }
    $url = [string](Get-PropertyValue $entry 'url')
    $hash = [string](Get-PropertyValue $entry 'hash')
    if (-not $url) {
        throw "$Path has no architecture.64bit.url"
    }
    $segments = $url -split '/'
    # The autoupdate template may legitimately be absent in a hand-written
    # manifest; remember that instead of failing.
    $autoupdate = Get-PropertyValue $document 'autoupdate'
    $autoupdateEntry = Get-PropertyValue (Get-PropertyValue $autoupdate 'architecture') '64bit'
    $autoupdateUrl = [string](Get-PropertyValue $autoupdateEntry 'url')

    return [pscustomobject]@{
        Path          = $Path
        Name          = [System.IO.Path]::GetFileNameWithoutExtension($Path)
        Text          = $text
        Version       = [string](Get-PropertyValue $document 'version')
        Url           = $url
        Hash          = $hash
        Asset         = $segments[$segments.Length - 1]
        AutoupdateUrl = $autoupdateUrl
    }
}

function Get-Sha256FromDigest {
    param(
        [string]$Digest
    )
    if ($Digest -match '^sha256:([0-9a-fA-F]{64})$') {
        return $Matches[1].ToLowerInvariant()
    }
    return $null
}

$curlExe = if ($env:OS -eq 'Windows_NT') { 'curl.exe' } else { 'curl' }
$tempDir = [System.IO.Path]::GetTempPath()

# One API call for the whole batch. The release LIST, not /releases/latest: a
# repo may keep a rolling release on top, and the list lets us skip drafts,
# prereleases and non-version tags explicitly.
if ($ReleaseJson) {
    $releaseFile = [System.IO.Path]::GetFullPath($ReleaseJson)
    if (-not (Test-Path -LiteralPath $releaseFile -PathType Leaf)) {
        throw "Release JSON not found: $releaseFile"
    }
    Write-Host "zapretcontrol: reading release list from $releaseFile"
    $releases = @(Get-Content -LiteralPath $releaseFile -Raw | ConvertFrom-Json)
}
else {
    $apiFile = Join-Path $tempDir ("zapretcontrol-{0}.json" -f [guid]::NewGuid().ToString('N'))
    $apiUrl = "$ApiBase/repos/$Repository/releases?per_page=30"
    $curlArgs = @('-fsSL', '--max-time', '60', '-H', 'Accept: application/vnd.github+json')
    if ($env:GH_API_TOKEN) {
        $curlArgs += @('-H', "Authorization: Bearer $($env:GH_API_TOKEN)")
    }
    try {
        Write-Host "zapretcontrol: fetching $apiUrl"
        & $curlExe @curlArgs -o $apiFile $apiUrl 2>$null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $apiFile)) {
            throw "GitHub API request failed (curl exit $LASTEXITCODE): $apiUrl"
        }
        # @() around the pipeline: ConvertFrom-Json unwraps a single-element
        # JSON array into a scalar, and a repository with one release would
        # then be mistaken for a non-list response.
        $releases = @(Get-Content -LiteralPath $apiFile -Raw | ConvertFrom-Json)
    }
    finally {
        [System.IO.File]::Delete($apiFile)
    }
}

if ($releases.Count -eq 0) {
    throw "GitHub API returned no releases for $Repository."
}
if ($null -ne (Get-PropertyValue $releases[0] 'message')) {
    throw "GitHub API answered with an error object for ${Repository}: $(Get-PropertyValue $releases[0] 'message')"
}

$selected = $null
foreach ($release in $releases) {
    if ((Get-PropertyValue $release 'draft') -eq $true) { continue }
    if ((Get-PropertyValue $release 'prerelease') -eq $true) { continue }
    $tag = [string](Get-PropertyValue $release 'tag_name')
    # The manifest version is the tag without its prefix: v2.0.0 -> 2.0.0.
    # A tag that is not a plain dotted version (e.g. a rolling "latest") is
    # not something a Scoop manifest can pin.
    $tagMatch = [regex]::Match($tag, '^v?(?<version>[0-9]+(?:\.[0-9]+){1,3})$')
    if (-not $tagMatch.Success) {
        Write-Host "zapretcontrol: skip release '$tag' (tag is not a dotted version)"
        continue
    }
    $selected = [pscustomobject]@{
        Tag     = $tag
        Version = $tagMatch.Groups['version'].Value
        Assets  = @(Get-PropertyValue $release 'assets')
    }
    break
}
if ($null -eq $selected) {
    throw "No published release of $Repository carries a dotted version tag."
}
Write-Host "zapretcontrol: latest release is $($selected.Tag) (version $($selected.Version))"

$results = [System.Collections.Generic.List[object]]::new()
foreach ($path in $ManifestPath) {
    $resolved = [System.IO.Path]::GetFullPath($path)
    $fact = Get-ManifestFact -Path $resolved

    $manifestAsset = if ($AssetName) { $AssetName } else { $fact.Asset }
    $asset = $null
    foreach ($candidate in $selected.Assets) {
        if ([string](Get-PropertyValue $candidate 'name') -ceq $manifestAsset) {
            $asset = $candidate
            break
        }
    }
    if ($null -eq $asset) {
        $available = @($selected.Assets | ForEach-Object { [string](Get-PropertyValue $_ 'name') }) -join ', '
        throw ("Release $($selected.Tag) of ${Repository} has no asset '$manifestAsset' " +
            "(available: ${available}). If the vendor renamed the asset, re-point " +
            "$($fact.Name) once with -AssetName; nothing was written.")
    }

    $newUrl = [string](Get-PropertyValue $asset 'browser_download_url')
    if (-not $newUrl) {
        throw "Asset '$manifestAsset' in $($selected.Tag) has no browser_download_url."
    }

    $hashSource = 'digest'
    $newHash = Get-Sha256FromDigest ([string](Get-PropertyValue $asset 'digest'))
    if (-not $newHash) {
        if ($NoDownloadHash) {
            throw ("Asset '$manifestAsset' in $($selected.Tag) has no sha256 digest and " +
                "-NoDownloadHash was given; refusing to write an unverified hash.")
        }
        # Older releases may predate `digest`; hashing the bytes is the same
        # answer at the cost of one download. This is the fallback only.
        $hashSource = 'download'
        $tmpAsset = Join-Path $tempDir ("zapretcontrol-{0}.asset" -f [guid]::NewGuid().ToString('N'))
        Write-Host "zapretcontrol: no digest for $manifestAsset, downloading it to hash (one-off cost)"
        try {
            & $curlExe -fsSL --max-time 600 -o $tmpAsset $newUrl 2>$null
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmpAsset)) {
                throw "Download failed (curl exit $LASTEXITCODE): $newUrl"
            }
            $newHash = (Get-FileHash -LiteralPath $tmpAsset -Algorithm SHA256).Hash.ToLowerInvariant()
        }
        finally {
            [System.IO.File]::Delete($tmpAsset)
        }
    }

    # Keep Scoop's own autoupdate template pointing at the same asset: swap the
    # old tag for "<tag prefix>$version". The tag prefix is whatever precedes
    # the version in the real tag ("v"), so a repo that drops the "v" stays
    # correct too. A URL without the /download/<tag>/ segment (not a GitHub
    # release asset) leaves the existing template alone instead of freezing a
    # versioned URL into it.
    $tagSegment = "/download/$($selected.Tag)/"
    if ($newUrl.Contains($tagSegment)) {
        $tagPrefix = if ($selected.Tag.EndsWith($selected.Version)) {
            $selected.Tag.Substring(0, $selected.Tag.Length - $selected.Version.Length)
        }
        else { 'v' }
        $newAutoupdateUrl = $newUrl.Replace($tagSegment, "/download/${tagPrefix}`$version/")
    }
    else {
        $newAutoupdateUrl = $fact.AutoupdateUrl
        if ($fact.AutoupdateUrl) {
            Write-Warning "asset url has no '$tagSegment' segment; autoupdate template left unchanged"
        }
    }

    $updated = $fact.Text
    $updated = Replace-Exact -Text $updated -Old ('"version": "' + $fact.Version + '"') `
        -New ('"version": "' + $selected.Version + '"') -What 'version'
    $updated = Replace-Exact -Text $updated -Old $fact.Url -New $newUrl -What 'download url'
    if ($fact.AutoupdateUrl -and $newAutoupdateUrl -ne $fact.AutoupdateUrl) {
        $updated = Replace-Exact -Text $updated -Old $fact.AutoupdateUrl `
            -New $newAutoupdateUrl -What 'autoupdate url'
    }
    if ($fact.Hash) {
        $updated = Replace-Exact -Text $updated -Old ('"hash": "' + $fact.Hash + '"') `
            -New ('"hash": "' + $newHash + '"') -What 'hash'
    }

    # Re-parse before writing: a manifest that does not load is worse than an
    # old one.
    $check = $updated | ConvertFrom-Json
    $checkEntry = Get-PropertyValue (Get-PropertyValue $check 'architecture') '64bit'
    $checkHash = [string](Get-PropertyValue $checkEntry 'hash')
    $versionOk = [string](Get-PropertyValue $check 'version') -eq $selected.Version
    $urlOk = [string](Get-PropertyValue $checkEntry 'url') -eq $newUrl
    $hashOk = if ($fact.Hash) { $checkHash -eq $newHash } else { $true }
    if (-not ($versionOk -and $urlOk -and $hashOk)) {
        throw "Rewritten $($fact.Name) does not read back as intended; nothing was written."
    }

    $changed = $updated -ne $fact.Text
    $written = $false
    if ($changed) {
        if ($PSCmdlet.ShouldProcess($resolved, "update $($fact.Name) to $($selected.Version)")) {
            # Same encoding as the rest of bucket/: UTF-8 without BOM.
            [System.IO.File]::WriteAllText($resolved, $updated, [System.Text.UTF8Encoding]::new($false))
            $written = $true
        }
    }

    $results.Add([pscustomobject]@{
        Name           = $fact.Name
        Path           = $resolved
        OldVersion     = $fact.Version
        Version        = $selected.Version
        Asset          = $manifestAsset
        Url            = $newUrl
        Hash           = $newHash
        HashSource     = $hashSource
        Changed        = $changed
        Written        = $written
    })

    if (-not $changed) {
        Write-Host ("{0}: unchanged ({1}; asset {2})" -f $fact.Name, $selected.Version, $manifestAsset)
    }
    else {
        if (-not $written) {
            Write-Host ("{0}: would update to {1} (-WhatIf; nothing written)" -f $fact.Name, $selected.Version)
        }
        elseif ($fact.Version -ne $selected.Version) {
            Write-Host ("{0}: version {1} -> {2}" -f $fact.Name, $fact.Version, $selected.Version)
        }
        else {
            Write-Host ("{0}: version {1} unchanged, repairing url/hash" -f $fact.Name, $selected.Version)
        }
        Write-Host ("  asset: {0} (hash from {1})" -f $manifestAsset, $hashSource)
        if ($fact.Url -ne $newUrl) { Write-Host ("  url:   {0} -> {1}" -f $fact.Url, $newUrl) }
        if ($fact.Hash -ne $newHash) { Write-Host ("  hash:  {0} -> {1}" -f $fact.Hash, $newHash) }
    }
}

$anyChanged = @($results | Where-Object { $_.Changed }).Count -gt 0
$versionOutput = ($results | ForEach-Object { "$($_.Name)=$($_.Version)" }) -join ','
$changedOutput = if ($anyChanged -and -not $WhatIfPreference) { 'true' } else { 'false' }
Set-OutputValue 'changed' $changedOutput
Set-OutputValue 'version' $versionOutput
exit 0
