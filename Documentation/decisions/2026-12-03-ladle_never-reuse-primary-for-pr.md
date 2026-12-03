---
title: Never open a PR session in the primary checkout
id: 2026-12-03-ladle
date: 2026-12-03
areas: [git, scaffold]
references: [2026-12-03-acorn]
tldr: The Git fallback fails when the PR head branch is checked out in the primary checkout instead of reusing it.
---

## Context

2026-12-03-acorn lets the Git fallback reuse any worktree whose branch matches the fetched PR commit. A PR whose head branch shares the primary checkout's branch name (such as `main`) and commit would then open its session in the primary checkout.

## Decision

`create_checkout` in `scaffold.sh` fails with a clear message when the worktree holding the PR head branch is the primary checkout. The primary checkout's branch and files stay as they were, and no Rex session opens. Linked worktrees that match the PR head are still reused.

## Alternatives Considered

Checking out the PR under a distinct `pr-N-<branch>` name would avoid the clash, but it adds a second branch per PR and departs from the existing fail-on-differ behaviour of 2026-12-03-acorn.

## Consequences

- A PR from a branch named like the primary's current branch needs the user to switch the primary checkout away first.
- The Worktrunk path is unchanged; Worktrunk decides its own checkout.
