---
title: Resolve a real python3 for the hermetic test PATH
id: 2026-12-03-quilt
date: 2026-12-03
areas: [tests, harness]
references: []
tldr: Link the host's real Python interpreter into the test PATH instead of a mise shim so host mise config cannot break the cleanup cases.
---

## Context

`tests/check.sh` builds a hermetic PATH by symlinking host tools into it. On a mise host `python3` resolves to a mise shim, and the cleanup terminal then loads the host's mise config. When that config is untrusted, the `Default confirm` case fails with "Rex could not open the cleanup prompt".

## Decision

Resolve `python3` before HOME and PATH become hermetic: ask the host interpreter for `sys.executable`, then fall back to `/usr/bin/python3`, `/usr/local/bin/python3` and `/opt/homebrew/bin/python3`. Skip any result that is the mise binary, and link the resolved real interpreter into `$test_dir/bin`. Environment-only isolation was rejected because the installed mise still reads the account's config directory when HOME changes.

## Alternatives Considered

Trusting the host mise config was rejected because it is not reproducible in CI. Setting `MISE_GLOBAL_CONFIG_FILE`, `MISE_CEILING_PATHS`, `MISE_TRUSTED_CONFIG_PATHS` or an isolated HOME still left mise reading the host config in the probe.

## Consequences

- The test PATH never invokes a mise shim, so cleanup cases pass regardless of host mise trust state.
- Hosts without mise keep working because `command -v python3` already points at a real interpreter.
- If only a mise shim is available and no standard interpreter exists, the suite fails with a clear message instead of a confusing cleanup error.
