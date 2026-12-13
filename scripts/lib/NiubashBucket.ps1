#Requires -Version 7.0
# Shared helpers for the niubash Scoop bucket.
#
# Every manifest is derived from the upstream GitHub releases of
# https://github.com/unixwin/niubash, so the bucket never hard-codes asset
# names that the project may rename:
#   * asset selection follows the release's own naming (stable
#     `<product>-win-<arch>.zip` first, then `<product>-v<version>-win-<arch>.zip`,
#     then the early `<product>-v<version>.zip` shape);
#   * hashes come from the asset `digest` field of the GitHub API (they equal
#     the release's SHA256SUMS sidecar), with that sidecar as a fallback;
#   * `extract_dir` is read from the archive itself (first zip entry), because
#     the packed top-level directory always carries the version even when the
#     asset name does not.
#
# The GitHub API allows 60 anonymous requests/hour, so set GITHUB_TOKEN or
# GH_TOKEN when running these scripts locally.

$ErrorActionPreference = 'Stop'

$script:UpstreamRepo = 'unixwin/niubash'
$script:UpstreamUrl  = 'https://github.com/unixwin/niubash'
$script:AppName      = 'niubash'
$script:RepoRoot     = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$script:ManifestDir  = Join-Path $script:RepoRoot 'bucket'
$script:ManifestPath = Join-Path $script:ManifestDir "$script:AppName.json"

$script:Description = 'AI-native bash for humans and AI agents: real bash syntax and Unix commands on native Windows, no WSL and no MSYS'
$script:Notes       = 'Run ''niu setup'' once to create the interactive rc (~/.niubashrc). Optional: run ''niu associate'' to add Niubash to the Windows ''Open with'' list for .sh and .bash files. Project docs: https://github.com/unixwin/niubash'
$script:PreUninstall = 'if ($cmd -eq ''uninstall'') { & "$dir\niu.exe" associate --remove --quiet }'

$script:Sha256SumsCache = @{}

function Get-GitHubApiHeaders {
    $headers = @{
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent'           = 'niubash-scoop-bucket'
    }
    $token = if ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } elseif ($env:GH_TOKEN) { $env:GH_TOKEN } else { $null }
    if ($token) { $headers.Authorization = "Bearer $token" }
    return $headers
}

function Invoke-GitHubApi {
    param(
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Query = @{}
    )

    $uri = "https://api.github.com/repos/$script:UpstreamRepo$Path"
    if ($Query.Count -gt 0) {
        $pairs = $Query.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }
        $uri += '?' + ($pairs -join '&')
    }
    $response = Invoke-RestMethod -Uri $uri -Headers (Get-GitHubApiHeaders) -Method Get -MaximumRedirection 5
    # PowerShell 7 returns JSON arrays as a single non-enumerated object; emit the
    # items one by one so callers can simply wrap the result in @(...).
    return ($response | ForEach-Object { $_ })
}

function Get-ReleaseVersion {
    param([Parameter(Mandatory)]$Release)
    return ([string]$Release.tag_name) -replace '^[vV]', ''
}

function Assert-ValidVersion {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Version)
    if ($Version -notmatch '^\d+\.\d+\.\d+$') {
        throw "Unsupported niubash version '$Version' (expected a release version such as 1.5.7)."
    }
    return $Version
}

function Get-NiubashRelease {
    <#
    .SYNOPSIS
    Returns the GitHub release for a version, or the latest stable release.
    #>
    param([string]$Version)

    if ([string]::IsNullOrWhiteSpace($Version)) {
        return Invoke-GitHubApi -Path '/releases/latest'
    }
    $tag = Assert-ValidVersion -Version $Version.Trim().TrimStart('v', 'V')
    return Invoke-GitHubApi -Path "/releases/tags/v$tag"
}

function Get-NiubashReleases {
    <#
    .SYNOPSIS
    Returns every published (non-draft, non-prerelease) release, oldest first.
    #>
    $releases = @()
    for ($page = 1; ; $page++) {
        $batch = @(Invoke-GitHubApi -Path '/releases' -Query @{ per_page = 100; page = $page })
        if ($batch.Count -eq 0) { break }
        $releases += $batch
        if ($batch.Count -lt 100) { break }
    }

    return $releases |
        Where-Object { -not $_.draft -and -not $_.prerelease } |
        Where-Object { (Get-ReleaseVersion -Release $_) -match '^\d+\.\d+\.\d+$' } |
        Sort-Object -Property { [datetime]$_.published_at }
}

function Get-ProductName {
    param([Parameter(Mandatory)]$Release)
    $names = @($Release.assets) | ForEach-Object { $_.name }
    if ($names -match '^niubash') { return 'niubash' }
    return 'winuxsh'
}

function Select-NiubashAsset {
    <#
    .SYNOPSIS
    Picks the portable Windows zip for an architecture.

    .DESCRIPTION
    Upstream publishes a stable alias (`niubash-win-x64.zip`) next to the
    versioned name (`niubash-v1.5.7-win-x64.zip`); the earliest releases only
    had the versioned name, and v0.7.0 shipped a single arch-less archive.
    #>
    param(
        [Parameter(Mandatory)]$Release,
        [Parameter(Mandatory)][ValidateSet('x64', 'arm64')][string]$Architecture
    )

    $version = Get-ReleaseVersion -Release $Release
    $product = Get-ProductName -Release $Release
    $assets = @($Release.assets)

    $candidates = @(
        "$product-win-$Architecture.zip"
        "$product-v$version-win-$Architecture.zip"
    )
    if ($Architecture -eq 'x64') {
        $candidates += "$product-v$version.zip"
    }

    foreach ($candidate in $candidates) {
        $asset = $assets | Where-Object { $_.name -eq $candidate } | Select-Object -First 1
        if ($asset) { return $asset }
    }
    return $null
}

function Get-ReleaseSha256Sums {
    param([Parameter(Mandatory)]$Release)

    $tag = [string]$Release.tag_name
    if ($script:Sha256SumsCache.ContainsKey($tag)) {
        return $script:Sha256SumsCache[$tag]
    }

    $sums = @{}
    $sumAsset = @($Release.assets) | Where-Object { $_.name -eq 'SHA256SUMS' } | Select-Object -First 1
    if ($sumAsset) {
        $text = Invoke-RestMethod -Uri $sumAsset.browser_download_url -Headers @{ 'User-Agent' = 'niubash-scoop-bucket' } -MaximumRedirection 5
        foreach ($line in ($text -split "\r?\n")) {
            if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$') {
                $sums[$Matches[2]] = $Matches[1].ToLowerInvariant()
            }
        }
    }

    $script:Sha256SumsCache[$tag] = $sums
    return $sums
}

function Get-AssetHash {
    <#
    .SYNOPSIS
    Returns the SHA256 of a release asset without downloading it.
    #>
    param(
        [Parameter(Mandatory)]$Asset,
        [Parameter(Mandatory)]$Release
    )

    $digest = $Asset.PSObject.Properties['digest']
    if ($digest -and ([string]$digest.Value) -match '^sha256:([0-9a-fA-F]{64})$') {
        return $Matches[1].ToLowerInvariant()
    }

    $sums = Get-ReleaseSha256Sums -Release $Release
    if ($sums.ContainsKey($Asset.name)) { return $sums[$Asset.name] }
    return $null
}

function Get-ZipFirstEntryName {
    param([Parameter(Mandatory)][byte[]]$Bytes)

    if ($Bytes.Length -lt 30) { return $null }
    if ($Bytes[0] -ne 0x50 -or $Bytes[1] -ne 0x4B -or $Bytes[2] -ne 0x03 -or $Bytes[3] -ne 0x04) { return $null }

    $nameLength = [BitConverter]::ToUInt16($Bytes, 26)
    if ($nameLength -le 0 -or $Bytes.Length -lt (30 + $nameLength)) { return $null }
    return [System.Text.Encoding]::UTF8.GetString($Bytes, 30, $nameLength)
}

function Get-ArchiveRootDirectory {
    <#
    .SYNOPSIS
    Reads the packed top-level directory of a remote zip from its first entry.

    .DESCRIPTION
    Only the first 8 KiB are requested, so this stays cheap even for the ~80 MB
    x64 archives. Returns an empty string when the payload sits at the archive
    root (then the manifest must not carry an `extract_dir`), and falls back to
    the caller's convention when the probe is unavailable.
    #>
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Fallback
    )

    $curl = Get-Command curl.exe -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (-not $curl) {
        Write-Warning "curl.exe not found; assuming archive root '$Fallback' for $Url"
        return $Fallback
    }

    $probe = Join-Path ([System.IO.Path]::GetTempPath()) ("niubash-probe-" + [guid]::NewGuid().ToString('N') + '.bin')
    try {
        # The exit code is deliberately ignored: if the server answers with the
        # whole file instead of a range, the first bytes still describe the first
        # entry, which is all this function needs.
        & $curl.Source --fail --silent --show-error --location --range 0-8191 --output $probe $Url *> $null

        if (-not (Test-Path $probe)) {
            throw "could not read the archive header"
        }
        $bytes = [System.IO.File]::ReadAllBytes($probe)
        $entry = Get-ZipFirstEntryName -Bytes $bytes
        if (-not $entry) {
            throw "the archive header has no readable first entry"
        }

        $segments = ($entry -replace '\\', '/').TrimStart('/').Split('/', [System.StringSplitOptions]::RemoveEmptyEntries)
        if ($segments.Count -le 1) { return '' }
        return $segments[0]
    } catch {
        Write-Warning "Could not probe $Url ($($_.Exception.Message)); assuming archive root '$Fallback'"
        return $Fallback
    } finally {
        Remove-Item -LiteralPath $probe -Force -ErrorAction Ignore
    }
}

function ConvertTo-BucketJson {
    <#
    .SYNOPSIS
    Serialises a manifest the way Scoop buckets are formatted (4-space indent).
    #>
    param([Parameter(Mandatory)]$InputObject)

    $json = $InputObject | ConvertTo-Json -Depth 20
    $lines = foreach ($line in ($json -split "\r?\n")) {
        if ($line -match '^( +)') {
            (' ' * ($Matches[1].Length * 2)) + $line.TrimStart(' ')
        } else {
            $line
        }
    }
    return (($lines -join "`n") + "`n")
}

function New-NiubashManifest {
    <#
    .SYNOPSIS
    Builds the bucket/niubash.json manifest text for a release.
    #>
    param([Parameter(Mandatory)]$Release)

    $version = Get-ReleaseVersion -Release $Release
    Assert-ValidVersion -Version $version | Out-Null
    $product = Get-ProductName -Release $Release

    $architectures = [ordered]@{}
    foreach ($arch in @('x64', 'arm64')) {
        $asset = Select-NiubashAsset -Release $Release -Architecture $arch
        if (-not $asset) {
            if ($arch -eq 'x64') {
                throw "Release $($Release.tag_name) has no Windows x64 zip asset."
            }
            Write-Warning "Release $($Release.tag_name) has no Windows arm64 zip asset; omitting arm64."
            continue
        }

        $hash = Get-AssetHash -Asset $asset -Release $Release
        if (-not $hash) {
            throw "Cannot determine the SHA256 of $($asset.name) in $($Release.tag_name)."
        }

        if ($asset.name -match '-win-arm64\.zip$') {
            $fallbackRoot = "$product-v$version-win-arm64"
        } elseif ($asset.name -match '-win-x64\.zip$') {
            $fallbackRoot = "$product-v$version-win-x64"
        } else {
            # v0.7.0 shipped one arch-less archive.
            $fallbackRoot = "$product-v$version"
        }

        $extractDir = Get-ArchiveRootDirectory -Url $asset.browser_download_url -Fallback $fallbackRoot

        $entry = [ordered]@{
            url  = $asset.browser_download_url
            hash = $hash
        }
        if ($extractDir) { $entry['extract_dir'] = $extractDir }

        $key = if ($arch -eq 'x64') { '64bit' } else { 'arm64' }
        $architectures[$key] = $entry
    }

    # The executable and its CLI surface were named winuxsh before 1.0.0.
    $bin = if ([version]$version -ge [version]'1.0.0') { 'niu.exe' } else { 'winuxsh.exe' }

    $manifest = [ordered]@{
        version      = $version
        description  = $script:Description
        homepage     = $script:UpstreamUrl
        license      = 'MIT'
        architecture = $architectures
        bin          = $bin
    }
    if ($bin -eq 'niu.exe') {
        $manifest['notes'] = $script:Notes
        $manifest['pre_uninstall'] = $script:PreUninstall
    }
    $manifest['checkver'] = [ordered]@{ github = $script:UpstreamUrl }

    # Only template the architectures the release actually shipped (v0.7.x was
    # x64-only), so autoupdate never invents an arm64 asset.
    $autoupdate = [ordered]@{ architecture = [ordered]@{} }
    foreach ($key in $architectures.Keys) {
        $arch = if ($key -eq '64bit') { 'x64' } else { 'arm64' }
        $autoupdate.architecture[$key] = [ordered]@{
            url         = "$script:UpstreamUrl/releases/download/v`$version/$product-win-$arch.zip"
            extract_dir = "$product-v`$version-win-$arch"
        }
    }
    $manifest['autoupdate'] = $autoupdate

    return ConvertTo-BucketJson -InputObject $manifest
}

function Save-NiubashManifest {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Content)

    if (-not (Test-Path -LiteralPath $script:ManifestDir)) {
        New-Item -ItemType Directory -Path $script:ManifestDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($script:ManifestPath, $Content)
}

function Get-CurrentManifestContent {
    if (Test-Path -LiteralPath $script:ManifestPath) {
        # Compare logically: the work tree checks out with CRLF (see .gitattributes).
        return ([System.IO.File]::ReadAllText($script:ManifestPath)) -replace "`r`n", "`n"
    }
    return ''
}

function Set-GitHubOutput {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )
    if ($env:GITHUB_OUTPUT) {
        "$Name=$Value" | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8
    }
}

function Invoke-Git {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
    $output = & git -C $script:RepoRoot @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    return [pscustomobject]@{ ExitCode = $exitCode; Output = ($output -join "`n") }
}

function Assert-CleanWorkTree {
    $status = Invoke-Git status --porcelain
    if ($status.ExitCode -ne 0) {
        throw "git status failed in '$script:RepoRoot': $($status.Output)"
    }
    if ($status.Output.Trim()) {
        throw "The work tree at '$script:RepoRoot' has uncommitted changes; commit or stash them before backfilling history."
    }
}

function Get-ManifestHistoryVersions {
    <#
    .SYNOPSIS
    Maps every niubash version already recorded in the git history of
    bucket/niubash.json to the commit that introduced it.
    #>
    $log = Invoke-Git log --format=%H -- bucket/niubash.json
    $versions = @{}
    if ($log.ExitCode -ne 0) { return $versions }

    foreach ($sha in ($log.Output -split "\r?\n" | Where-Object { $_ -match '^[0-9a-f]{7,40}$' })) {
        $show = Invoke-Git show "${sha}:bucket/niubash.json"
        if ($show.ExitCode -ne 0) { continue }
        if ($show.Output -match '"version"\s*:\s*"([^"]+)"') {
            $versions[$Matches[1]] = $sha
        }
    }
    return $versions
}

function Save-ManifestCommit {
    <#
    .SYNOPSIS
    Stages and commits bucket/niubash.json when it differs from HEAD.
    #>
    param([Parameter(Mandatory)][string]$Message)

    $null = Invoke-Git add -- bucket/niubash.json

    $diff = Invoke-Git diff --cached --quiet -- bucket/niubash.json
    if ($diff.ExitCode -eq 0) { return $false }
    if ($diff.ExitCode -ne 1) {
        throw "git diff failed: $($diff.Output)"
    }

    $commit = Invoke-Git commit --quiet -m $Message
    if ($commit.ExitCode -ne 0) {
        throw "git commit failed: $($commit.Output)"
    }
    return $true
}
