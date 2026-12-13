#Requires -Version 7.0
<#
.SYNOPSIS
Backfills the complete niubash release history into the bucket's git history.

.DESCRIPTION
Backs the "Backfill manifests" workflow. Scoop resolves `scoop install
niubash@<version>` from the git history of bucket/niubash.json (or from the
scoop.sh index), not from extra `niubash@<version>.json` files. This script
therefore writes the manifest of every past release in chronological order and
commits each one, so the whole history becomes installable while HEAD keeps
pointing at the newest version.

Versions already present in the history are skipped, so the workflow can be
re-run safely; use -Force to regenerate every manifest.

.PARAMETER Force
Regenerate manifests for versions that are already in the git history.

.PARAMETER Since
Only backfill releases at or after this version (e.g. 1.0.0). The
NIUBASH_SINCE environment variable is used when the parameter is omitted.

.EXAMPLE
./scripts/backfill-manifests.ps1

.EXAMPLE
./scripts/backfill-manifests.ps1 -Since 1.0.0
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [string]$Since = $env:NIUBASH_SINCE
)

. (Join-Path $PSScriptRoot 'lib/NiubashBucket.ps1')

if ($env:NIUBASH_FORCE -eq 'true') { $Force = $true }

Assert-CleanWorkTree

$identity = Invoke-Git config user.email
if ($identity.ExitCode -ne 0 -or -not $identity.Output.Trim()) {
    throw "git user.name and user.email are not configured; set them before backfilling."
}

$sinceVersion = $null
if (-not [string]::IsNullOrWhiteSpace($Since)) {
    $sinceVersion = [version](Assert-ValidVersion -Version $Since.Trim().TrimStart('v', 'V'))
}

$releases = @(Get-NiubashReleases)
if ($releases.Count -eq 0) { throw 'No published niubash releases found.' }

$known = if ($Force) { @{} } else { Get-ManifestHistoryVersions }

$committed = @()
foreach ($release in $releases) {
    $version = Get-ReleaseVersion -Release $release
    if ($sinceVersion -and ([version]$version -lt $sinceVersion)) { continue }
    if ($known.ContainsKey($version)) { continue }

    $content = New-NiubashManifest -Release $release
    if ((Get-CurrentManifestContent) -ne $content) {
        Save-NiubashManifest -Content $content
    }
    if (Save-ManifestCommit -Message "niubash: backfill manifest for $version") {
        $committed += $version
        Write-Host "committed $version"
    }
}

# HEAD must end on the newest release, even when older versions were the only
# ones missing above.
$latestRelease = Get-NiubashRelease
$latestVersion = Get-ReleaseVersion -Release $latestRelease
$latestContent = New-NiubashManifest -Release $latestRelease
if ((Get-CurrentManifestContent) -ne $latestContent) {
    Save-NiubashManifest -Content $latestContent
}
if (Save-ManifestCommit -Message "niubash: update manifest to $latestVersion") {
    if ($committed -notcontains $latestVersion) { $committed += $latestVersion }
    Write-Host "committed $latestVersion (latest)"
}

Write-Host "Backfilled $($committed.Count) manifest commit(s); HEAD is niubash $latestVersion."

Set-GitHubOutput -Name 'commits' -Value $committed.Count
Set-GitHubOutput -Name 'versions' -Value ($committed -join ',')

if ($env:GITHUB_STEP_SUMMARY) {
    $lines = @(
        "## niubash manifest backfill"
        ''
        "HEAD: **$latestVersion** — $($committed.Count) commit(s) written."
        ''
    )
    if ($committed.Count -gt 0) {
        $lines += 'Versions:'
        $lines += ''
        $lines += ($committed | ForEach-Object { "- ``$_``" })
    } else {
        $lines += 'Nothing to do: the git history already covers every published release.'
    }
    $lines | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
}
