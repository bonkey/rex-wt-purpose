---
title: Start new branches without an upstream
id: 2026-12-03-kettle
date: 2026-12-03
areas: [scaffold, worktrunk, git]
references: []
tldr: New purpose branches keep the remote default base but never track it, so push and pull do not target the default branch.
---

## Context

The default base resolves to `refs/remotes/origin/<default>` when `origin/HEAD` exists. Git's default `branch.autoSetupMerge` makes a branch started from a remote-tracking ref track it, so `git push` refused the mismatched name and `git pull` would merge the default branch.

## Decision

`scaffold.sh` passes `--no-track` to `git worktree add -b`. Worktrunk's `wt switch --create` has no such flag, so after Worktrunk creates the branch the scaffold runs `git branch --unset-upstream` when `branch.<name>.merge` is set. The base stays the remote default ref in both paths.

## Alternatives Considered

Omitting `--base` for Worktrunk in default mode, as Herdr did. Rejected because Worktrunk's own default branch choice could differ from the Git fallback's base, so the two paths would start from different commits.

## Consequences

- New branches need `git push -u` on first push, as with a branch made from a local ref.
- The Worktrunk path depends on Git config after creation. A failed unset only logs a warning.
