# niubash-bucket

<!-- [![Update manifest](https://github.com/QZLin/niubash-bucket/actions/workflows/update-manifest.yml/badge.svg)](https://github.com/QZLin/niubash-bucket/actions/workflows/update-manifest.yml) [![Backfill manifests](https://github.com/QZLin/niubash-bucket/actions/workflows/backfill-manifests.yml/badge.svg)](https://github.com/QZLin/niubash-bucket/actions/workflows/backfill-manifests.yml) -->

A Scoop bucket for [niubash](https://github.com/unixwin/niubash) — AI-native bash
for humans and AI agents: real bash syntax and Unix commands on native Windows,
no WSL and no MSYS.

## Install

```powershell
scoop bucket add niubash https://github.com/QZLin/niubash-bucket
scoop install niubash
```

The manifest installs the portable Windows archive (`x64` and `arm64`), shims
`niu.exe` onto `PATH`, and keeps the bundled `winuxcmd` tree inside the Scoop app
directory. Run `niu setup` once to create the interactive rc (`~/.niubashrc`).

## Install a specific version

Scoop resolves `niubash@<version>` from the git history of
`bucket/niubash.json`, so every published release is installable:

```powershell
scoop install niubash@1.5.6
```

Older releases are also listed by `scoop info niubash` where Scoop's historical
manifest lookup is available (`use_git_history`, enabled by default).

## How the manifests are maintained

`bucket/niubash.json` is generated from the GitHub releases of
[`unixwin/niubash`](https://github.com/unixwin/niubash); nothing in it is
hand-edited. Two manually triggered workflows keep it up to date:

| Workflow | File | What it does |
| --- | --- | --- |
| **Update manifest** | `.github/workflows/update-manifest.yml` | Creates or updates `bucket/niubash.json` for the latest release (or a version given as input), then commits and pushes. |
| **Backfill manifests** | `.github/workflows/backfill-manifests.yml` | Writes the manifest of every past release in chronological order and commits each one, so `scoop install niubash@<old>` keeps working. HEAD always ends on the latest version. |

Both workflows run only on `workflow_dispatch`. Trigger them from
`Actions` → the workflow → `Run workflow`, or with the GitHub CLI:

```pwsh
# publish the latest release
gh workflow run update-manifest.yml -R QZLin/niubash-bucket

# publish one specific release
gh workflow run update-manifest.yml -R QZLin/niubash-bucket -f version=1.5.6

# fill in the whole release history (safe to re-run)
gh workflow run backfill-manifests.yml -R QZLin/niubash-bucket

# only the releases from 1.0.0 on, regenerating existing manifests
gh workflow run backfill-manifests.yml -R QZLin/niubash-bucket -f since=1.0.0 -f force=true
```

Each manifest is derived from the release itself, so upstream renames do not
break the generator:

- asset selection prefers the stable `niubash-win-<arch>.zip` name, then
  `niubash-v<version>-win-<arch>.zip`, then the early `winuxsh-v<version>.zip`
  shape;
- hashes come from the release asset digests (identical to its `SHA256SUMS`
  sidecar), so no archive has to be downloaded;
- `extract_dir` is read from the archive's first entry, because the packed
  top-level directory always carries the version even when the asset name does
  not;
- pre-1.0.0 releases keep their `winuxsh.exe` entry point and do not get the
  `niu associate` uninstall hook.

### Running the scripts locally

```pwsh
# GitHub API access; without a token only 60 requests/hour are allowed
$env:GITHUB_TOKEN = gh auth token

# latest release (or -Version 1.5.6)
./scripts/update-manifest.ps1

# backfill the history (-Since 1.0.0 / -Force available)
./scripts/backfill-manifests.ps1
```

The backfill script requires a clean work tree and commits each version itself;
push the result afterwards. Shared helpers live in
`scripts/lib/NiubashBucket.ps1`.

## Layout

```text
bucket/niubash.json       # latest release, generated
scripts/update-manifest.ps1
scripts/backfill-manifests.ps1
scripts/lib/NiubashBucket.ps1
bin/                      # generic Scoop bucket helpers (checkver, checkhashes, ...)
```

## Notes

- The bucket only publishes Windows archives; the upstream Linux/macOS/Android
  builds are out of Scoop's scope.
- Upstream also proposes a manifest for the Extras bucket
  ([ScoopInstaller/Extras#19334](https://github.com/ScoopInstaller/Extras/pull/19334)).
  This bucket tracks the same portable zip assets.
