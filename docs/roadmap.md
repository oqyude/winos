# Roadmap

Last updated: 2026-12-20

This document tracks pending work for `winos`, grouped by area and checked
against the code at the date above. Completed items stay listed so old task
numbers remain traceable; the status column is the single source of truth for
what is still open.

## Status legend

| Symbol | Meaning |
|---|---|
| ✅ done | implemented in the repository |
| 🟡 partial | some part is implemented, the remainder is listed |
| 📋 planned | not started |
| 💡 idea | deliberately not prioritized |
| ⛔ dropped | rejected or superseded |

## Overview

| # | Item | Status | Notes |
|---|---|---|---|
| F1 | `-Force` for drift/conflict actions | ✅ done | `Invoke-SafeAction -Force` in `src/modules/common/State.ps1`; passed from `symlink-manager.ps1` and `plugin-manager.ps1`. |
| F2 | Snapshot diff | ✅ done | `Get-StateDrift` in `src/modules/common/State.ps1`; used by plugin deployment `status`. |
| F3 | `README.md` | ✅ done | Root README documents install, CLI, configuration and layout. |
| F4 | `isolate` method state probing | 📋 planned | `isolate` entries are still skipped by state-probe; `data/isolate/EqualizerAPO.ps1` is not invoked. Decide whether to implement the method or remove the dead entry/script. |
| F5 | Per-mapping `enabled` flag | 📋 planned | Entries have an entry-level `enabled`; individual `mappings` do not yet. |
| F6 | Backward-compat aliases (`deploy`/`clean`/`redeploy`) | 💡 idea | Old imperative actions are gone; aliases are not implemented. |
| F7 | Split `common/State.ps1` | 📋 planned | Still one engine file mixing probe, compare, apply and format; see review R-8. |
| F8 | CI integration | 📋 planned | `.gitea/workflows/` only contains bucket update jobs. `scripts/lint.ps1` and `scripts/test.ps1` exist and return non-zero on failure, but no workflow invokes them. |
| F9 | Drift detection exit code | 🟡 partial | `apply`/`revert` exit 1 on failed or `-Force`-blocked links and `verify` exits 1 on findings. The legacy `scripts/snapshot.ps1 -Plan` still exits 0 on drift. |
| F10 | Logging / audit for `apply` | 📋 planned | No per-day apply log is written; snapshots are the current audit trail. |
| F11 | Integration tests for symlink-manager | ✅ done | `tests/state.Tests.ps1` and the wider suite cover probe, compare, apply, safe reparse removal and exit codes. |
| F12 | Tests for EqualizerAPO | 📋 planned | Blocked on F4: `data/isolate/EqualizerAPO.ps1` is not wired into any action. |
| F13 | Pester configuration | ✅ done | `scripts/test.ps1` configures Pester (`New-PesterConfiguration`) and gates on failures; a separate config file is not needed for the single entry point. |
| F14 | Architecture overview | 📋 planned | `docs/architecture.md` does not exist. `docs/host-paths.md`, `docs/scheduler.md` and the module docs cover parts of the system. |
| F15 | Configuration reference | 📋 planned | No `docs/config-reference.md` yet; `README.md` documents the main `data/data.json` fields. |
| F16 | Changelog | 📋 planned | `CHANGELOG.md` is still absent. |
| F17 | Path normalization sweep | 📋 planned | `src/host-paths.ps1` owns data/host path resolution; remaining `Resolve-Path` and path-joining usages have not been audited and normalized. |
| F18 | Configuration validation script | 📋 planned | No `scripts/validate-config.ps1`; schema checks are embedded in the modules. |
| F19 | Scoop bucket manifest management | 🟡 partial | `bucket/` has 17 manifests and `.gitea/workflows/` updates several of them, plus `scripts/update-manifest.sh`. Schema validation / version bump helper is not implemented. |

## Remaining focus

1. **F8** — wire `scripts/lint.ps1` and `scripts/test.ps1` into CI so the
   existing test suite and linter actually gate pushes.
2. **F4/F12** — decide `isolate`: implement state probing and tests, or drop
   the dead entry/script instead of silently skipping it.
3. **F7** — split `src/modules/common/State.ps1` into probe / compare / apply
   as the file keeps growing.
4. **F15/F14** — configuration reference and architecture overview.
5. **F16** — add `CHANGELOG.md`; tie the version to one source instead of
   `main.ps1` and `bucket/winos.json`.
6. **F18/F19** — configuration validation and bucket manifest schema checks.
