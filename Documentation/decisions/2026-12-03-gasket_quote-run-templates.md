---
title: Quote values in run templates for Bash
id: 2026-12-03-gasket
date: 2026-12-03
areas: [worktree, session]
references: []
tldr: Expand each configured placeholder once with Bash quoting so paths and branch names reach the command as literal arguments.
---

## Context

The run menu accepts shell commands. Rex passes those commands as arguments, and Git checkout paths can contain spaces and shell metacharacters.

## Decision

In scaffold.sh, expand the configured template in one pass. Use Bash's percent-q formatter for each value and start Bash explicitly in the new Rex terminal.

## Alternatives Considered

Manual single-quote escaping failed on a checkout path containing an apostrophe in the headless test.

## Consequences

- Users write placeholders unquoted so each inserted value gets the command's intended argument boundaries.
- An expanded value containing placeholder text remains intact.
