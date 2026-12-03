---
title: Verify the fetched PR head before reusing a branch
id: 2026-12-03-acorn
date: 2026-12-03
areas: [git, scaffold]
references: [2026-12-03-ladle]
tldr: The Git fallback opens a PR session only when the checkout matches the fetched PR commit.
---

## Context

PRs and local branches can share a name while pointing to different commits.

## Decision

`scaffold.sh` fetches the requested PR head into a temporary ref unique to the scaffold. Git creates the local branch at the fetched commit when it is absent. An existing branch must match that commit, and the scaffold verifies the worktree's branch and commit before opening the Rex session.

## Alternatives Considered

Fetching into `FETCH_HEAD` would let concurrent fetches overwrite the result before the scaffold reads it.

## Consequences

- Each Git fallback PR request contacts origin, including requests to reuse a worktree.
- A conflicting local branch and its checkout stay in place for the user to reconcile.
