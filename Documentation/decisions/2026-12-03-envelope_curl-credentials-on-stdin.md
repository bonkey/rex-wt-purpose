---
title: Pass lookup credentials to curl on stdin
id: 2026-12-03-envelope
date: 2026-12-03
areas: [jira, linear, scaffold]
references: [2026-12-03-turnip]
tldr: Linear and Jira credentials reach curl through a config read from stdin, so they never appear in the process list.
---

## Context

`scaffold.sh` passed `LINEAR_API_KEY` as a `-H` header and the Jira user and token as `-u` to curl. Any local user can read curl's argv with `ps` for the length of the request. Decision 2026-12-03-turnip binds the Jira credentials to `JIRA_ORIGIN` and fixes TLS and redirect behavior, but does not cover argv exposure.

## Decision

`curl_config_line` in `scaffold.sh` prints one curl config directive (`header = "Authorization: ..."` or `user = "user:token"`), escaping `\` and `"`. The shell builtin `printf` pipes that line into curl, which reads it with `-K -`. A credential that contains a line break is rejected, because it would start a new config directive; the Jira lookup then fails with a message. The Jira call keeps `-q` as its first argument, so curl still skips the user's default config while honoring the explicit stdin config.

## Alternatives Considered

A here-string was suggested as an equal option. Bash 3.2, the macOS system shell, backs here-strings with a temporary file, which would put the secret on disk briefly, so the pipe was chosen.

## Consequences

- Credentials never appear in curl's argv; the test fixture records the stdin config to prove it.
- Credentials containing CR or LF no longer work. Real API keys and tokens do not contain them.
- curl's stdin is taken by the config, so these lookups cannot also read a request body from stdin.
