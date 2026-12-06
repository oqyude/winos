# winos

**Symlink orchestrator and Windows configuration manager.**

`winos` keeps application configuration in one place and links it into where
each application expects to find it. It also manages a small set of Windows
integrations (cursor themes) and background services that start at logon.

The model is *state-probe*: `winos` looks at what is on disk right now,
compares it with what the configuration declares, and reports the difference.
Nothing is applied that was not declared, and every write is reported.

---

## Requirements

- Windows
- PowerShell 5.1 or newer (`pwsh` recommended)
- For development only: [Pester](https://pester.dev) 5.x+, [PSScriptAnalyzer](https://github.com/PowerShell/PSScriptAnalyzer)

No administrator rights are required. Creating a junction for a directory does
not need elevation; creating a *symbolic link* on some Windows configurations
does — see [Symlinks](#symlinks-and-elevation).

## Install

```powershell
git clone https://github.com/oqyude/winos
cd winos
.\main.ps1 --help
```

Or through Scoop, using the manifest in `bucket/winos.json`:

```powershell
scoop install winos
```

`winos.cmd` is a thin launcher that calls `main.ps1` with the same arguments,
so `winos symlink-manager plan` and `.\main.ps1 symlink-manager plan` are
equivalent.

## Usage

### Command line

```
winos <module> <action>
winos service <name> <action>
```

Running `winos` with no arguments opens an interactive menu.

| Module | Alias | Actions | Destructive |
|---|---|---|---|
| Config Persistence | `symlink-manager` | `plan`, `apply`, `snapshot` | — |
| Plugin Deployment | `plugin-manager` | `plan`, `apply`, `revert`, `snapshot`, `status`, `adopt`, `verify` | `revert`, `adopt` |
| Essentials | `essentials` | `install`, `uninstall` | `uninstall` |
| opencode-serve | `opencode-serve` | `setup`, `remove`, `status`, `start`, `stop` | `remove` |
| herdr-serve | `herdr-serve` | `setup`, `remove`, `status`, `start`, `stop` | `remove` |

The two `*-serve` modules are also reachable through the two-level
`winos service <name> <action>` grammar, which exists for callers that think
in services rather than in module verbs.

```powershell
winos symlink-manager plan
winos plugin-manager status
winos service herdr-serve status
```

### Flags

| Flag | Where | Meaning |
|---|---|---|
| `-Force` | `main.ps1` | passed through to the module: allows replacing a drifted link instead of reporting it |
| `-WhatIf` | interactive menu | preview only. The menu offers it before every destructive verb. On the command line, preview the equivalent verb first (`plan`, `status`) |
| `--help`, `--version` | `main.ps1` | usage and version |

### Destructive verbs

`revert`, `adopt`, `uninstall` and `remove` change system state. In the
interactive menu they are never reachable with a single keypress: the menu
offers a preview first and requires the word `y` to run for real.

## Configuration

### Application config — `data/data.json`

Schema version 2:

```json
{
  "version": 2,
  "persistRoot": "$persist",
  "symlinks": [
    {
      "name": "AIMP",
      "enabled": true,
      "from": "$persist\\$name",
      "to": "$env:USERPROFILE\\scoop\\persist\\aimp\\Profile",
      "mappings": [
        { "from": "AudioLibrary", "to": "AudioLibrary" }
      ]
    }
  ]
}
```

| Field | Meaning |
|---|---|
| `version` | schema version, currently `2` |
| `persistRoot` | root all persisted config lives under |
| `symlinks[].name` | application name; also the folder name under the persist root |
| `symlinks[].enabled` | `false` breaks the link instead of maintaining it |
| `symlinks[].from` | source path — tokens: `$persist`, `$env:USERPROFILE`, `$name` |
| `symlinks[].to` | destination path the application reads |
| `symlinks[].mappings[]` | per-file entries under `from` to link individually |

`from` must live under `$persist`; the exceptions are listed explicitly in
`tests/vars.Tests.ps1`.

### Plugin manifests — `manifests/<Plugin Folder>.json`

One file per plugin folder. Sections:

| Section | Meaning |
|---|---|
| `Name`, `Description` | human-readable identity |
| `Links` | junctions to create — tokens use the `%VAR%` form (`%ProgramFiles%`) |
| `Copy` | trees to copy out of the vendor installer |
| `Registry` | `.reg` files to import |
| `Process` | scripts to run (before revert, after apply) |

The plugin library itself is treated as **read-only** — `winos` never writes
into it. Its location is declared per host — see
[Per-host paths](#per-host-paths).

### Per-host paths

Absolute paths rot. `S:\Git`, `C:\Tools` and `S:\Plugins` were hardcoded at
their use sites, and on a host with a different layout they pointed at
nothing without saying so. They are **declared per host** now, in one file:

```
<data dir>\hosts\<COMPUTERNAME>.json
```

`<data dir>` is the synced store (`%USERPROFILE%\Storage\winos\data`) when it
exists and the repository's own `data\` directory otherwise. **That precedence
is unchanged** — what changed is that the choice is printed on every run
instead of being a silent `if`:

```
winos: data dir = C:\Users\me\Storage\winos\data (machine store); host declaration = ...\hosts\DESKTOP.json (read)
```

A host with no declaration file keeps working on the built-in defaults
(`S:\Git`, `C:\Tools`, `S:\Plugins`), and the tool warns once, naming the
file it looked for. It never fails silently.

| Field | Meaning | Built-in default |
|---|---|---|
| `projectsDir` | the checkout root of this host | `S:\Git` |
| `toolsDir` | where the tools live | `C:\Tools` |
| `pluginRoot` | the plugin library (read-only) | `S:\Plugins`, else `%USERPROFILE%\Plugins` |
| `taskWorkingDirectory` | where a scheduled task starts | follows `projectsDir` |
| `tasks` | optional per-task overrides (`script`, `errorLog`) | none |

`%VAR%` and `$env:VAR` are expanded in every path. `hosts/example.json` is a
filled-in example; copy it next to the machine's own name. Full description:
[`docs/host-paths.md`](docs/host-paths.md).

### Scoop bucket — `bucket/`

Scoop manifests, including `bucket/winos.json` for installing `winos` itself.
`bucket/*.json` are kept current automatically by CI
(`.gitea/workflows/auto-update.yml`); `manifests/*.json` are plugin manifests
and are maintained by hand.

Two upstreams have a dedicated updater of their own:

| Manifest | Workflow | Version / hash come from |
|---|---|---|
| `kvrt` | `.gitea/workflows/update-kvrt.yml` | `kvrt.xml` (product version + databases timestamp); unversioned `latest` URL, so no hash is pinned and the generic loop cannot lead it |
| `zapretcontrol`, `zapretcontrol6` | `.gitea/workflows/update-zapretcontrol.yml` | the release **tag** (`v2.0.0` → `2.0.0`) and the asset **`digest`**; one script updates both files, each pinned to its own asset (`ZapretControl-8.0.zip` / `ZapretControl-6.0.zip`) |

The ZapretControl release tag and its asset filenames use different numbering
(`v1.6.3` next to `ZapretControl-8.0.zip`), so a version read from one and a url
read from the other never converged — that is why the manifests were excluded
from the generic loop by name. Both fields now come from the same release
object, the manifests name the real assets, and the generic loop leads them as
well; the dedicated workflow stays the cheaper path (hash from `digest`, no
download) and the one that repairs a manifest the generic path cannot read.

**A re-uploaded asset under an unchanged tag is invisible to that CI**
(2026-11-04). `checkver` compares VERSIONS, so a vendor that replaces the
release file for an existing tag leaves the manifest's `hash` stale while the
version stays correct — every install then fails on the hash check, and no
scheduled update will ever notice. `incy-desktop` 3.9.0 was exactly this: the
asset was re-uploaded 2026-11-02 under the tag published 2026-10-18.
When a hash mismatch appears on a version that has not changed, the
authoritative value is `assets[].digest` from
`https://api.github.com/repos/<owner>/<repo>/releases/tags/<tag>` (sha256
computed by GitHub) — check it against the downloaded bytes before editing the
manifest.

`scripts/check-hashes.sh` is that check in executable form: it walks
`bucket/*.json`, reads `assets[].digest` for each GitHub release asset and
compares it with the manifest `hash` (`ok` / `stale-hash` / `stale-version` /
`no-digest` / `not-github` / `unknown`). It exits 1 on `stale-hash` only; a
newer release is a warning, and "the API did not answer" is never a failure.

## State

| File | Tracked? | Meaning |
|---|---|---|
| `data/state/symlink-snapshot.json` | no (machine-local) | last observed state of every config symlink; the baseline for drift detection |
| `state/plugin-deployment.json` | yes | allowlist of deployed plugins |
| `state/plugin-deployment-snapshot.json` | no (machine-local) | last observed plugin deployment, regenerated on every run |

Snapshots are written as a side effect of every action, including `plan`.

## Development

```powershell
.\scripts\test.ps1    # Pester suite
.\scripts\lint.ps1    # PSScriptAnalyzer over src/, tests/, scripts/
```

Both scripts exit non-zero on failure, and both fail loudly when their tool or
their target tree is missing — a green run means the tree was actually
examined.

## Repository layout

```
winos/
  main.ps1              # entry point: CLI routing + interactive menu
  winos.cmd             # launcher
  src/
    init.ps1            # bootstrap: sets $root, never changes the working directory
    vars.ps1            # module registry + shared paths
    modules/
      symlink-manager.ps1
      essentials.ps1
      herdr-serve.ps1        + herdr-serve/runner.ps1
      opencode-serve.ps1     + opencode-serve/runner.ps1
      common/State.ps1       # symlink engine: probe, compare, apply, report
      methods/               # symlink.ps1, isolate.ps1
      plugins/               # plugin deployment module
  data/                 # data.json + per-application isolate scripts
  manifests/            # one manifest per plugin folder
  bucket/               # Scoop manifests
  scripts/              # lint, test and maintenance scripts
  tests/                # Pester suite
  docs/                 # per-module documentation
```

## Symlinks and elevation

The symlink engine probes what exists and creates the link that matches the
declared state. On Windows, creating a **symbolic link** for a file needs
either administrator rights or Developer Mode; creating a **junction** for a
directory does not. The engine creates junctions for directories and symbolic
links for files, so the elevation requirement depends on the entry.

## License

MIT — see [LICENSE](LICENSE).
