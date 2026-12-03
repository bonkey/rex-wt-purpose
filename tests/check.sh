#!/usr/bin/env bash
set -euo pipefail

export PROJECT
PROJECT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
scratch=${HORNED_SCRATCH:-"$PROJECT"}
mkdir -p "$scratch"
scratch=$(cd "$scratch" && pwd -P)
# Resolve a real Python interpreter before HOME and PATH become hermetic. On a
# mise host `command -v python3` is a shim to the mise binary; linking that into
# the test PATH makes the cleanup terminal load the host's mise config, which
# fails when the config is untrusted. Ask the host interpreter for its own path,
# falling back to standard locations, so the suite never invokes a mise shim.
resolve_python3() {
  local candidate resolved
  for candidate in "$(command -v python3 2>/dev/null || true)" \
    /usr/bin/python3 /usr/local/bin/python3 /opt/homebrew/bin/python3; do
    [[ -n "$candidate" && -x "$candidate" ]] || continue
    resolved=$("$candidate" -c 'import sys; print(sys.executable)' 2>/dev/null) || continue
    [[ -n "$resolved" && -x "$resolved" ]] || continue
    [[ "$(basename "$resolved")" != mise ]] || continue
    printf '%s\n' "$resolved"
    return 0
  done
  return 1
}
if ! real_python3=$(resolve_python3); then
  printf 'Could not find a real python3 interpreter (is only a mise shim available?)\n' >&2
  exit 1
fi
test_dir=$(mktemp -d "$scratch/.rex-wt-purpose-check.XXXXXX")
finish() {
  local status=$?
  if [[ "$status" != 0 ]]; then
    printf 'Failed near line %s (status %s)\n' "$1" "$status" >&2
    for log in "$test_dir"/home/.local/state/rex/rex-wt-purpose/scaffold.*; do
      if [[ -f "$log" ]]; then cat "$log" >&2; fi
    done
    if [[ -f "$test_dir/rex.jsonl" ]]; then cat "$test_dir/rex.jsonl" >&2; fi
  fi
  rm -rf -- "$test_dir"
}
trap 'finish "$LINENO"' EXIT
export TMPDIR="$test_dir"
export HOME="$test_dir/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME" "$test_dir/plugins" "$test_dir/bin"
ln -s "$PROJECT" "$test_dir/plugins/rex-wt-purpose"
ln -s "$PROJECT/tests/fixtures/rex" "$test_dir/bin/rex"
for tool in jq git; do
  # Prefer a real system binary: on a mise host `command -v` yields a shim that
  # runs mise, which fails on an untrusted host config.
  if [[ -x /usr/bin/$tool ]]; then
    resolved=/usr/bin/$tool
  else
    resolved=$(command -v "$tool") || {
      printf 'Cannot resolve %s for the test harness\n' "$tool" >&2
      exit 1
    }
  fi
  if [[ $(basename "$(readlink -f "$resolved")") == mise ]]; then
    printf 'Refusing %s: %s is a mise shim; link a real binary instead\n' "$tool" "$resolved" >&2
    exit 1
  fi
  ln -s "$resolved" "$test_dir/bin/$tool"
done
ln -s "$real_python3" "$test_dir/bin/python3"
"${LUA_BIN:-lua}" "$PROJECT/tests/action.lua" "$test_dir/plugins" "$PROJECT/README.md"

export PATH="$test_dir/bin:/usr/bin:/bin"
export REX_BIN_DIR="$test_dir/bin"
export FIXTURE_LOG="$test_dir" SOURCE_SESSION='session:01a10000-0000-7000-8000-000000000002'
export UNRELATED_SESSION='session:01a10000-0000-7000-8000-000000000001'
export PRIMARY_SESSION='session:01a10000-0000-7000-8000-000000000003'
export NEW_SESSION='session:01a10000-0000-7000-8000-000000000004'
export AGENT_BLOCK='block:01a10000-0000-7000-8000-000000000004'
export CLEANUP_BLOCK='block:01a10000-0000-7000-8000-000000000005'
export UNRELATED_REPO="$test_dir/unrelated" SOURCE_REPO="$test_dir/linked checkout"
primary="$test_dir/primary repo's & project"
mkdir -p "$UNRELATED_REPO"
git init -q -b main "$primary"
git -C "$primary" config user.name Tester
git -C "$primary" config user.email tester@example.invalid
printf '%s\n' source > "$primary/tracked"
printf '%s\n' ignored > "$primary/.gitignore"
git -C "$primary" add .
git -C "$primary" commit -qm main
git -C "$primary" worktree add -qb linked "$SOURCE_REPO" HEAD
printf '%s\n' linked > "$SOURCE_REPO/linked-only"
git -C "$SOURCE_REPO" add linked-only
git -C "$SOURCE_REPO" commit -qm linked
mkdir "$primary/subdir"
ln -s "$primary/subdir" "$test_dir/primary alias"
export PRIMARY_CWD="$test_dir/primary alias"
export WTP_SOURCE_SESSION="$SOURCE_SESSION" WTP_SOURCE_BLOCK='block:01a10000-0000-7000-8000-000000000002'
export WTP_BRANCH_PREFIX='feat/' WTP_SLUG_COMMAND=false

label_file="$HOME/.local/state/rex/labels/$NEW_SESSION.json"
mkdir -p "$(dirname "$label_file")"
printf '%s\n' '{"purpose":"old","icon":{"glyph":null,"colors":[false,7]}}' > "$label_file"
origin="$test_dir/pull origin.git"
git init -q --bare "$origin"
git -C "$SOURCE_REPO" push -q "$origin" HEAD:refs/pull/41/head
git -C "$primary" remote add origin https://github.com/acme/repo.git
git -C "$primary" config "url.file://$origin.insteadOf" https://github.com/acme/repo.git
git -C "$primary" update-ref refs/remotes/origin/main main
git -C "$primary" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$primary" branch feat/rebuild-queue
git -C "$primary" update-ref refs/remotes/origin/feat/rebuild-queue-2 HEAD

run_worker() {
  : > "$FIXTURE_LOG/rex.jsonl"
  (cd "$SOURCE_REPO" && bash "$PROJECT/scaffold.sh" "$@")
}

run_worker 'Rebuild queue!' default '' true
checkout=$(cat "$FIXTURE_LOG/worktree")
[[ $(git -C "$checkout" branch --show-current) == feat/rebuild-queue-3 ]] || exit 1
[[ -f "$checkout/tracked" && ! -e "$checkout/linked-only" ]] || exit 1
[[ -z $(git -C "$primary" for-each-ref --format='%(upstream)' refs/heads/feat/rebuild-queue-3) ]] || exit 1
jq -e '. == {"purpose":"Rebuild queue!","icon":{"glyph":null,"colors":[false,7]}}' "$label_file" >/dev/null
jq -es --arg primary "$PRIMARY_SESSION" --arg session "$NEW_SESSION" '
  map(select(.[0] == "new" or .[0] == "session" or .[0] == "wait" or .[0] == "run")) |
  length == 2 and .[0][1] == "feat/rebuild-queue-3" and
  .[1] == ["session","move",$session,"--after",$primary]
' "$FIXTURE_LOG/rex.jsonl" >/dev/null
printf '%s\n' 'PASS shell session, collisions, untracked default base, placement and label merge'

state_dir="$HOME/.local/state/rex/rex-wt-purpose"
touch -t 202001010000 "$state_dir/scaffold.expired" "$state_dir/unrelated.expired"
touch "$state_dir/scaffold.recent"
mkdir "$state_dir/scaffold.directory"
touch -t 202001010000 "$state_dir/scaffold.directory"
run_worker 'Prune logs' default '' true
[[ ! -e "$state_dir/scaffold.expired" ]] || exit 1
[[ -f "$state_dir/scaffold.recent" && -f "$state_dir/unrelated.expired" && -d "$state_dir/scaffold.directory" ]] || exit 1
[[ $(find "$state_dir" -type f -name 'scaffold.*' -newer "$state_dir/scaffold.recent" | wc -l | tr -d ' ') == 1 ]] || exit 1
printf '%s\n' 'PASS scaffold log pruning keeps recent logs and the current log'

unset WTP_SLUG_COMMAND
for fixture in swift gh curl; do ln -s "$PROJECT/tests/fixtures/provider" "$test_dir/bin/$fixture"; done
export LINEAR_API_KEY=stub JIRA_USER=stub-user JIRA_API_TOKEN=stub-token
export JIRA_ORIGIN=https://jira.example.invalid

MODEL_RESULT=slug WTP_BRANCH_PREFIX= run_worker 'Warm the cache' current '' true
checkout=$(cat "$FIXTURE_LOG/worktree")
[[ $(git -C "$checkout" branch --show-current) == fix-cache-warm-up ]] || exit 1
[[ -f "$checkout/linked-only" ]] || exit 1
grep -qF 'Purpose: Warm the cache' "$FIXTURE_LOG/model-prompt"
printf '%s\n' 'PASS Swift slug subprocess, sanitization, empty prefix and current base'

verify_url() {
  local url=$1 expected_branch=$2 title=$3
  run_worker "$url" default '' true
  local checkout
  checkout=$(cat "$FIXTURE_LOG/worktree")
  [[ $(git -C "$checkout" branch --show-current) == "$expected_branch" ]] || exit 1
  jq -e --arg title "$title" '.purpose == $title' "$label_file" >/dev/null
}
verify_url 'https://linear.app/acme/issue/XY-99/ignore-this-title' 'feat/XY-99-linear-api-title' 'Linear API title'
[[ $(cat "$FIXTURE_LOG/curl-config") == 'header = "Authorization: stub"' ]] || exit 1
jq -es 'map(select(.[0] == "curl")) | length == 1 and
  (.[0] | (index(["-K","-"]) != null) and all(.[]; . != "stub" and (contains("Authorization") | not)))' \
  "$FIXTURE_LOG/provider.jsonl" >/dev/null
: > "$FIXTURE_LOG/provider.jsonl"
verify_url 'https://linear.app/acme/issue/XY-98/url-slug-fallback' 'feat/XY-98-url-slug-fallback' 'url slug fallback'
: > "$FIXTURE_LOG/provider.jsonl"
JIRA_API_TOKEN='stub"to\ken' verify_url 'https://jira.example.invalid/browse/ABC-123' 'feat/ABC-123-jira-api-title' 'Jira API title'
[[ $(cat "$FIXTURE_LOG/curl-config") == 'user = "stub-user:stub\"to\\ken"' ]] || exit 1
jq -es 'map(select(.[0] == "curl")) == [["curl","-q","-fsS","--max-time","10","-K","-",
  "https://jira.example.invalid/rest/api/3/issue/ABC-123?fields=summary,description"]]' \
  "$FIXTURE_LOG/provider.jsonl" >/dev/null

reject_jira_line_break() {
  : > "$FIXTURE_LOG/provider.jsonl"
  if JIRA_API_TOKEN=$'stub-token\nurl = "https://other.example.invalid"' \
    run_worker 'https://jira.example.invalid/browse/ABC-123' default '' true; then return 1; fi
  [[ ! -s "$FIXTURE_LOG/provider.jsonl" ]] || exit 1
  jq -es 'all(.[0] != "new") and any(.[0] == "run" and (.[-2] | contains("line breaks")))' \
    "$FIXTURE_LOG/rex.jsonl" >/dev/null
}
TIMEFORMAT='PASS Jira credentials with a line break are rejected (%Rs)'
time reject_jira_line_break

reject_jira_url() {
  : > "$FIXTURE_LOG/provider.jsonl"
  if JIRA_ORIGIN="$1" run_worker "$2" default '' true; then return 1; fi
  [[ ! -s "$FIXTURE_LOG/provider.jsonl" ]] || exit 1
  jq -es 'all(.[0] != "new") and any(.[0] == "run" and (.[-2] | contains("JIRA_ORIGIN")))' \
    "$FIXTURE_LOG/rex.jsonl" >/dev/null
}
while IFS='|' read -r jira_origin url; do
  TIMEFORMAT="PASS Jira origin boundary for $url (%Rs)"
  time reject_jira_url "$jira_origin" "$url"
done <<'JIRA_CASES'
https://jira.example.invalid|https://other.example.invalid/browse/ABC-123
https://jira.example.invalid|https://jira.example.invalid.other.example.invalid/browse/ABC-123
https://jira.example.invalid|https://jira.example.invalid:8443/browse/ABC-123
https://jira.example.invalid|http://jira.example.invalid/browse/ABC-123
|https://jira.example.invalid/browse/ABC-123
JIRA_CASES

verify_url 'https://github.com/acme/repo/issues/42' 'feat/42-github-issue-title' 'GitHub issue title'
verify_url 'https://example.invalid/page' 'feat/page-title' 'Page title'
verify_page_entities() {
  PAGE_TITLE=$1 verify_url 'https://example.invalid/titled' "$3" "$2"
  grep -qxF "Ticket title: $2" "$FIXTURE_LOG/model-prompt"
}
while IFS='|' read -r page_title decoded_title expected_branch; do
  TIMEFORMAT="PASS page title entities in $page_title (%Rs)"
  time verify_page_entities "$page_title" "$decoded_title" "$expected_branch"
done <<'ENTITY_CASES'
Foo &amp; Bar &#39;x&#39; &quot;y&quot; &mdash; z|Foo & Bar 'x' "y" — z|feat/foo-bar-x-y-z
&lt;a&gt; &apos;b&apos;&nbsp;&ndash; c|<a> 'b' – c|feat/a-b-c
Dash &#x2014; &#X41;&#8212;&#66; end|Dash — A—B end|feat/dash-a-b-end
Fix A &amp; B &#8211; Docs|Fix A & B – Docs|feat/fix-a-b-docs
Once &amp;lt;b&amp;gt; &unknown; &#0; &#xD800;|Once &lt;b&gt; &unknown; &#0; &#xD800;|feat/once-lt-b-gt-unknown-0-xd800
ENTITY_CASES
if run_worker 'https://example.invalid/no-title' default '' true; then exit 1; fi
jq -es 'all(.[0] != "new")' "$FIXTURE_LOG/rex.jsonl" >/dev/null
printf '%s\n' 'PASS Linear, Jira, GitHub issue, and page titles and lookup failure'

reject_pr_conflict() {
  if run_worker 'https://github.com/acme/repo/pull/41' default '' true; then return 1; fi
  jq -es 'all(.[0] != "new") and any(.[0] == "run" and (.[-2] | contains("differs from the pull request head")))' \
    "$FIXTURE_LOG/rex.jsonl" >/dev/null
}

git -C "$primary" branch review/feature main
TIMEFORMAT='PASS conflicting local PR branch (%Rs)'
time reject_pr_conflict
[[ $(git -C "$primary" log -1 --format=%s refs/heads/review/feature) == main ]] || exit 1
git -C "$primary" branch -D review/feature >/dev/null

printf '' > "$FIXTURE_LOG/provider.jsonl"
verify_url 'https://github.com/acme/repo/pull/41' 'review/feature' 'Pull request title'
pr_path=$(cat "$FIXTURE_LOG/worktree")
[[ -f "$pr_path/linked-only" ]] || exit 1
PR_TITLE= verify_url 'https://github.com/acme/repo/pull/41' 'review/feature' 'https://github.com/acme/repo/pull/41'
[[ $(cat "$FIXTURE_LOG/worktree") == "$pr_path" ]] || exit 1
jq -es 'length == 2 and all(.[0] == "gh")' "$FIXTURE_LOG/provider.jsonl" >/dev/null
printf '%s\n' 'PASS PR head fetch, checkout reuse, title fallback and slug bypass'

git -C "$SOURCE_REPO" commit --allow-empty -qm 'Updated PR head'
git -C "$SOURCE_REPO" push -q "$origin" HEAD:refs/pull/41/head
TIMEFORMAT='PASS stale linked PR checkout (%Rs)'
time reject_pr_conflict
[[ $(git -C "$pr_path" log -1 --format=%s HEAD) == linked ]] || exit 1
[[ $(git -C "$pr_path" branch --show-current) == review/feature ]] || exit 1

reject_primary_pr_branch() {
  if PR_BRANCH=main run_worker 'https://github.com/acme/repo/pull/41' default '' true; then return 1; fi
  jq -es 'all(.[0] != "new") and any(.[0] == "run" and (.[-2] | contains("checked out in the primary checkout")))' \
    "$FIXTURE_LOG/rex.jsonl" >/dev/null
}
git -C "$primary" push -q "$origin" +main:refs/pull/41/head
primary_head=$(git -C "$primary" rev-parse main)
TIMEFORMAT='PASS PR branch checked out in the primary checkout (%Rs)'
time reject_primary_pr_branch
[[ $(git -C "$primary" symbolic-ref HEAD) == refs/heads/main ]] || exit 1
[[ $(git -C "$primary" rev-parse main) == "$primary_head" ]] || exit 1
[[ -z $(git -C "$primary" status --porcelain) ]] || exit 1

export PRIMARY_SESSION=''
CHECK_COMMAND=yes run_worker 'Check template' default \
  'printf "%s\n" {{branch}} {{label}} {{path}}' false
checkout=$(cat "$FIXTURE_LOG/worktree")
[[ -d "$checkout" ]] || exit 1
[[ $(head -2 "$FIXTURE_LOG/agent") == $'feat/check-template\ncheck-template' ]] || exit 1
[[ $(tail -1 "$FIXTURE_LOG/agent") == "$checkout" ]] || exit 1
jq -es 'all(.[0] != "session" and .[0] != "wait" and .[0] != "run")' "$FIXTURE_LOG/rex.jsonl" >/dev/null
printf '%s\n' 'PASS command arguments, missing primary session and disabled cleanup'

verify_cleanup() {
  local purpose=$1 expected=$2
  rm -f "$FIXTURE_LOG/cleanup"
  run_worker "$purpose" default 'agent --configured-argument' true
  local checkout
  checkout=$(cat "$FIXTURE_LOG/worktree")
  git -C "$primary" show-ref --verify --quiet "refs/heads/$(jq -rs 'map(select(.[0] == "new"))[0][1]' "$FIXTURE_LOG/rex.jsonl")"
  case $expected in
    removed)
      [[ ! -e "$checkout" ]] || exit 1
      [[ $(grep -oF '[Y/n]' "$FIXTURE_LOG/cleanup" | wc -l | tr -d ' ') == 1 ]] || exit 1
      jq -es --arg session "$NEW_SESSION" --arg block "$AGENT_BLOCK" '
        map(select(.[0] == "wait" or .[0] == "run" or .[1] == "close")) |
        length == 3 and
        .[0] == ["wait","--json","-s",$session,$block] and .[1][0:4] == ["run","-s",$session,"-c"] and
        .[2] == ["block","close","-s",$session,$block]
      ' "$FIXTURE_LOG/rex.jsonl" >/dev/null ;;
    declined|refused)
      [[ -d "$checkout" ]] || exit 1
      [[ $(grep -oF '[Y/n]' "$FIXTURE_LOG/cleanup" | wc -l | tr -d ' ') == 1 ]] || exit 1
      [[ $(grep -cF '[waited for key]' "$FIXTURE_LOG/cleanup") == "${WAITED:-0}" ]] || exit 1
      jq -es 'all(.[1] != "close")' "$FIXTURE_LOG/rex.jsonl" >/dev/null ;;
    kept)
      [[ -d "$checkout" && ! -e "$FIXTURE_LOG/cleanup" ]] || exit 1
      jq -es 'all(.[0] != "run" and .[1] != "close")' "$FIXTURE_LOG/rex.jsonl" >/dev/null ;;
  esac
}

while IFS='|' read -r purpose expected wait_result answer dirty ignored waited; do
  TIMEFORMAT="PASS $purpose (%Rs)"
  time WAIT_RESULT="$wait_result" ANSWER="$answer" DIRTY="$dirty" IGNORED="$ignored" WAITED="$waited" \
    verify_cleanup "$purpose" "$expected"
done <<'CASES'
Default confirm|removed|success|default||yes|0
Nonzero exit|removed|nonzero|yes|||0
Decline cleanup|declined|success|no|||0
Dismiss cleanup|declined|success|eof|||0
Changed during confirmation|declined|success|change|||1
Untracked changes|kept|success|yes|untracked||0
Unstaged changes|kept|success|yes|unstaged||0
Staged changes|kept|success|yes|staged||0
Failed wait|kept|failed|yes|||0
Ambiguous wait|kept|ambiguous|yes|||0
CASES

printf '%s\n' '{"other":"retained"} {"invalid":true}' > "$label_file"
cp "$label_file" "$test_dir/invalid-label"
run_worker 'Invalid metadata' default 'agent' true
cmp -s "$label_file" "$test_dir/invalid-label"
[[ -d "$(cat "$FIXTURE_LOG/worktree")" ]] || exit 1
jq -es 'all(.[0] != "wait" and .[0] != "run")' "$FIXTURE_LOG/rex.jsonl" >/dev/null
rm "$label_file"
if START_FAIL=yes run_worker 'Launch failed' default '' true; then exit 1; fi
[[ -d "$(cat "$FIXTURE_LOG/worktree")" && ! -e "$label_file" ]] || exit 1
jq -es 'any(.[0] == "run" and .[6] == "Worktree failed")' "$FIXTURE_LOG/rex.jsonl" >/dev/null
printf '%s\n' 'PASS invalid metadata and launch failure preserve the checkout'

ln -s "$PROJECT/tests/fixtures/provider" "$test_dir/bin/wt"
TIMEFORMAT='PASS Worktrunk workflow (%Rs)'
time verify_cleanup 'Worktrunk workflow' removed
jq -es 'map(select(.[0] == "wt")) |
  length == 2 and .[0][3] == "switch" and .[1][3:] == ["remove","--no-delete-branch","--foreground"]' \
  "$FIXTURE_LOG/provider.jsonl" >/dev/null
[[ -z $(git -C "$primary" for-each-ref --format='%(upstream)' refs/heads/feat/worktrunk-workflow) ]] || exit 1
printf '%s\n' 'PASS Worktrunk creation and branch-retaining removal'

TIMEFORMAT='PASS Worktrunk hook approval refusal (%Rs)'
time WT_REQUIRE_APPROVAL=yes WAITED=1 verify_cleanup 'Worktrunk requires approval' refused
grep -qF 'Could not remove the worktree.' "$FIXTURE_LOG/cleanup"

printf '%s\n' 'All Rex worktree tests passed.'
