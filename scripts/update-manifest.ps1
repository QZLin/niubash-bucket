#Requires -Version 7.0
<#
.SYNOPSIS
Creates or updates bucket/niubash.json for the latest niubash release.

.DESCRIPTION
Backs the "Update manifest" workflow. Resolves the newest published release of
https://github.com/unixwin/niubash (or the version passed with -Version), then
writes a manifest for it. Running it again for an already published version is
a no-op.

.PARAMETER Version
Release version to publish, e.g. 1.5.7. Defaults to the latest GitHub release.
The NIUBASH_VERSION environment variable is used when the parameter is omitted.

.EXAMPLE
./scripts/update-manifest.ps1

.EXAMPLE
./scripts/update-manifest.ps1 -Version 1.5.6
#>
[CmdletBinding()]
param(
    [string]$Version = $env:NIUBASH_VERSION
)

. (Join-Path $PSScriptRoot 'lib/NiubashBucket.ps1')

$release = Get-NiubashRelease -Version $Version
$resolvedVersion = Get-ReleaseVersion -Release $release
$content = New-NiubashManifest -Release $release

$changed = (Get-CurrentManifestContent) -ne $content
if ($changed) {
    Save-NiubashManifest -Content $content
}

$architectures = @($release.assets | ForEach-Object { $_.name } | Where-Object { $_ -match '-win-(x64|arm64)\.zip$' })
Write-Host "niubash $resolvedVersion ($($release.tag_name), published $($release.published_at))"
Write-Host "  manifest: bucket/niubash.json"
Write-Host "  changed : $changed"
Write-Host "  assets  : $($architectures -join ', ')"

Set-GitHubOutput -Name 'version' -Value $resolvedVersion
Set-GitHubOutput -Name 'changed' -Value $changed.ToString().ToLowerInvariant()

if ($env:GITHUB_STEP_SUMMARY) {
    @(
        "## niubash $resolvedVersion"
        ''
        "| field | value |"
        "| --- | --- |"
        "| release | [$($release.tag_name)]($script:UpstreamUrl/releases/tag/$($release.tag_name)) |"
        "| published | $($release.published_at) |"
        "| manifest | ``bucket/niubash.json`` |"
        "| changed | $changed |"
    ) | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
}
