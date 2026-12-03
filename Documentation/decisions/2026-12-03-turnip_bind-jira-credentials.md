---
title: Bind Jira credentials to the server's Jira origin
id: 2026-12-03-turnip
date: 2026-12-03
areas: [jira, scaffold]
references: []
tldr: Authenticated Jira lookups require a matching HTTPS origin in the Rex server environment.
---

## Context

A pasted Jira-shaped link previously selected the host that received the server's Jira credentials.

## Decision

`scaffold.sh` uses `JIRA_ORIGIN` to construct the authenticated request. The link's HTTPS origin must match it exactly, including an explicit port. Curl uses its default TLS verification and redirect behavior for this request, with its config file disabled.

## Alternatives Considered

No other approaches were evaluated.

## Consequences

- Existing Jira setups must set `JIRA_ORIGIN` alongside their credentials.
- A Jira link outside the configured origin fails before checkout creation.
