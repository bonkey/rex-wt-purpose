---
title: Preserve Worktrunk hook approval during cleanup
id: 2026-12-03-saucer
date: 2026-12-03
areas: [cleanup, worktrunk]
references: []
tldr: Rex confirms worktree removal while Worktrunk enforces its own hook approvals.
---

## Context

The Rex cleanup prompt asks permission to remove a worktree and keep its branch. Worktrunk project hooks can run commands defined in that worktree.

## Decision

`cleanup.sh` runs Worktrunk removal with its normal hook approval checks and with stdin closed. If Worktrunk refuses removal, retain the worktree and show the path to its diagnostics.

## Alternatives Considered

Skipping all hooks would retain a single confirmation but would also bypass approved cleanup hooks.

## Consequences

- Previously approved hooks still run during noninteractive removal.
- When hooks require approval, Worktrunk leaves the checkout in place.
