# rex-wt-purpose

Turn a short purpose or a ticket URL into a Git branch, a worktree, and a [Rex](https://www.superlogical.com/rex) session running your chosen command. This is the Rex counterpart of [herdr-wt-purpose](https://github.com/bonkey/herdr-wt-purpose).

## Install

On the machine running the Rex server:

```sh
git clone https://github.com/bonkey/rex-wt-purpose ~/.config/rex/plugins/rex-wt-purpose
```

Add these lines to `~/.config/rex/init.lua`:

```lua
package.path = os.getenv("HOME") .. "/.config/rex/plugins/?/init.lua;" .. package.path
require("rex-wt-purpose").setup({})
rex.bind("alt+cmd+shift+n", "wt_purpose_create")
```

Run `rex config reload`. Search for **Worktree from purpose** in the command palette or use the opt-in binding above. The plugin targets the documented Rex 0.1.0-preview.21 action and CLI contracts.

The server needs Bash, Git with `git worktree list --porcelain -z`, jq, and curl on its PATH. Detached exec locates the Rex CLI in `REX_BIN_DIR` when the variable is available, then through the server's PATH. If Rex is only on PATH inside Rex terminals, copy the `REX_BIN_DIR` value from a terminal into the server's startup environment or add that directory to its PATH.

- **Swift and Apple Intelligence** run the bundled Foundation Models backend on a Mac with a compatible SDK and Apple Intelligence enabled. The worker falls back to a slug derived from the purpose when the backend fails or gives an empty result.
- **Worktrunk** (`wt`) handles checkout creation and removal with its hooks when available. Preapprove trusted project hooks in Worktrunk before using this action. If Worktrunk requires hook approval during cleanup, the checkout stays in place. Git handles checkouts when `wt` is absent.
- **Linear** uses `LINEAR_API_KEY` for issue details and can get a title from a URL with a title slug.
- **Jira** uses `JIRA_USER` and `JIRA_API_TOKEN` to look up `/browse/KEY-123` links on the HTTPS origin set in the Rex server's `JIRA_ORIGIN`, for example `https://jira.example.com`. Include the port in `JIRA_ORIGIN` if it appears in the links.
- **GitHub** uses an authenticated `gh` for issue and PR details. Git fallback for PRs requires a matching GitHub `origin` and Git credentials if the remote needs them. It fetches the PR head on each request and reuses a same-named local branch only if the commit matches. A conflict keeps the branch and reports an error, and so does a PR head branch checked out in the primary checkout, which never hosts a PR session. Worktrunk can resolve PRs directly.

Credentials and provider binaries must be available to the Rex server. The worker passes the Linear and Jira credentials to `curl` on standard input, so they never appear in its command line, and rejects credentials that contain a line break. The selected agent command runs in the new terminal and needs its own executable on that terminal's PATH.

## Behavior and keys

1. Invoke the action from a terminal in a Git checkout. Enter a short purpose or paste one URL, then choose a command or **shell**. Empty input and prompt cancellation stop the action.
2. The detached worker resolves a URL to its ticket or page title. A title lookup failure stops the worker before checkout creation. GitHub PR links use the PR head branch directly and store the URL if the title is unavailable.
3. For a new branch, the worker joins the configured prefix, any ticket key or GitHub issue number, and an ASCII slug of up to 40 characters. Local and `origin` collisions add `-2`, `-3`, and so on. The default base uses the available repository default ref, with HEAD as the fallback. A new branch has no upstream, even when its base is `origin`'s default branch. The Git fallback creates a sibling of the primary checkout.
4. Rex opens a session labeled with the branch and starts the chosen command in the worktree. If a Rex session has a terminal in the primary checkout, the new session moves after the first such session. The worker stores the purpose in `~/.local/state/rex/labels/<full-session-id>.json` for rex-fm-title.
5. After Rex confirms the command exited, a clean linked checkout gets one confirmation in a separate terminal. Enter or yes removes the checkout and keeps the branch. Declining, dismissing, or making changes keeps the checkout. When the checkout changed or could not be removed, the terminal keeps the message and its log path on screen until you press a key. The prompt mentions ignored files when present. The plain shell and the `offer_remove = false` setting skip cleanup.
6. Each run writes a log to `~/.local/state/rex/rex-wt-purpose/scaffold.*`. The worker deletes these logs after 14 days.

Optional bindings call the same action with the current branch as the base or with Claude's plan-mode argument removed from the selected command. A PR still uses its own head.

```lua
rex.bind("ctrl+alt+shift+n", "wt_purpose_create", { base = "current" })
rex.bind("ctrl+alt+shift+h", "wt_purpose_create", { mode = "direct" })
```

Background diagnostics are in `~/.local/state/rex/rex-wt-purpose/scaffold.*`. If the worker can reach the source session, it also opens a **Worktree failed** terminal there for errors that stop the scaffold.

## Configuration

Pass any of these four options to `setup`:

| Option | Default | Behavior |
| --- | --- | --- |
| `slug_command` | `swift <plugin>/slug.swift` | Bash command that reads the prompt on stdin and writes a slug on stdout. |
| `branch_prefix` | `<username>/` | Set to `""` for an unprefixed branch. |
| `offer_remove` | `true` | Offers to remove a clean checkout after the selected command exits. |
| `run` | Claude, Codex, OpenCode, Vibe, shell | An ordered array of entries with `name` and `command` fields. A supplied array replaces the menu. |

The default menu entries are shown below. An empty command starts the plain shell. Bash interprets the configured commands. Use the unquoted placeholders `{{branch}}`, `{{label}}` (branch without the configured prefix), and `{{path}}` for shell-escaped values.

```lua
require("rex-wt-purpose").setup({
  run = {
    { name = "claude", command = "claude --allow-dangerously-skip-permissions --permission-mode plan --name {{label}}" },
    { name = "codex", command = "codex --yolo" },
    { name = "opencode", command = "opencode --auto" },
    { name = "vibe", command = "vibe --yolo --trust" },
    { name = "shell", command = "" },
  },
})
```

## Development

Run the headless suite with Bash, Git, jq, Python 3, and a Lua interpreter that supports Lua 5.1 syntax:

```sh
LUA_BIN=lua5.1 bash tests/check.sh
```

Set `LUA_BIN` to the Lua executable available on your machine, or omit it to use `lua`. The suite stubs Rex and the provider tools, uses disposable Git repositories, and exercises the cleanup terminal in a PTY. It needs no live Rex server, provider credentials, or Foundation Models invocation.

## License

MIT
