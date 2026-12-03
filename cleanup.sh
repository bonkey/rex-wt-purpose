#!/bin/bash
set -u

mode=$1
checkout=$2
primary=$3
branch=$4

identity() {
  local gitdir common root
  [[ "$checkout" != "$primary" ]] || return 1
  root=$(git -C "$checkout" rev-parse --show-toplevel 2>/dev/null) || return 1
  [[ "$(cd -- "$root" && pwd -P)" == "$checkout" ]] || return 1
  [[ "$(git -C "$checkout" symbolic-ref --quiet HEAD)" == "refs/heads/$branch" ]] || return 1
  gitdir=$(git -C "$checkout" rev-parse --absolute-git-dir) || return 1
  common=$(git -C "$primary" rev-parse --absolute-git-dir) || return 1
  [[ "$gitdir" == "$common"/worktrees/* ]] || return 1
  local inode
  inode=$(stat -c '%d:%i' "$gitdir" 2>/dev/null || stat -f '%d:%i' "$gitdir") || return 1
  printf '%s:%s\n' "$gitdir" "$inode"
}

clean() {
  local status
  [[ "$(identity)" == "$expected" ]] || return 1
  status=$(git -C "$checkout" status --porcelain=v1 --untracked-files=all --ignore-submodules=none) || return 1
  [[ -z "$status" ]]
}

if [[ "$mode" == --identity ]]; then identity; exit $?; fi
expected=$5
[[ -n "$expected" ]] || exit 1
if [[ "$mode" == --check ]]; then clean; exit $?; fi
[[ "$mode" == --prompt && -t 0 ]] || exit 1

rex=$6
session=$7
agent_block=$8
log=$9

# The cleanup block closes when this script exits. Keep each message that
# follows a confirmation on screen until the user dismisses it.
keep_message() {
  printf '%s\n' "$1"
  IFS= read -r -s -n 1 -p 'Press any key to close.' _ || true
  printf '\n'
}

clean || exit 0
ignored=$(git -C "$checkout" ls-files --others --ignored --exclude-standard --directory) || exit 0
note=
if [[ -n "$ignored" ]]; then note=' (removes gitignored files)'; fi
printf 'Remove worktree %q%s, keep branch %q? [Y/n] ' "$checkout" "$note" "$branch"
IFS= read -r answer || exit 0
case $answer in ""|[Yy]*) ;; *) exit 0 ;; esac

clean || { keep_message 'The worktree changed. Keeping it.'; exit 0; }
cd -- "$primary" || { keep_message 'Could not enter the primary checkout. Keeping the worktree.'; exit 1; }
if command -v wt >/dev/null; then
  # The checkout path is already verified. Target the current worktree from that path
  # so a similarly named branch cannot shadow it.
  # Worktrunk still requires its own project hook approvals.
  remove=(wt -C "$checkout" remove --no-delete-branch --foreground)
else
  remove=(git worktree remove -- "$checkout")
fi
if ! "${remove[@]}" </dev/null >>"$log" 2>&1; then
  keep_message "Could not remove the worktree. See $log"
  exit 1
fi

"$rex" block close -s "$session" "$agent_block" >>"$log" 2>&1 || true
# The cleanup block closes itself on exit. No other Rex resources are targeted.
