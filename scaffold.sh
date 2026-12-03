#!/bin/bash
# Resolve one purpose, create its checkout, and coordinate its Rex session.
set -u
set -o pipefail

plugin_root=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
if [[ -n "${REX_BIN_DIR:-}" ]]; then export PATH="$REX_BIN_DIR:$PATH"; fi
rex=$(command -v rex) || rex=
state="$HOME/.local/state/rex/rex-wt-purpose"
original_umask=$(umask)
umask 077
mkdir -p "$state" || exit 1
log=$(mktemp "$state/scaffold.XXXXXX") || exit 1
# Keep two weeks of scaffold logs. Each run writes a new one.
find "$state" -maxdepth 1 -type f -name 'scaffold.*' -mmin +20160 ! -path "$log" -delete 2>/dev/null || true
# Restrict state files without changing the project's checkout, hooks, or agent umask.
umask "$original_umask"

warn() { printf '%s\n' "$*" >> "$log"; }
fail() {
  warn "$1"
  if [[ -n "$rex" && -n "${WTP_SOURCE_SESSION:-}" ]]; then
    "$rex" run -s "$WTP_SOURCE_SESSION" -c "$PWD" --label 'Worktree failed' \
      --focus=false --keep-open -- /bin/bash -c 'printf "%s\nLog: %s\n" "$1" "$2"' \
      bash "$1" "$log" >/dev/null 2>&1 || true
  fi
  exit 1
}

[[ $# == 4 ]] || fail 'The worktree scaffold expects a purpose, base, command, and cleanup setting.'
input=$1
base_mode=$2
run=$3
offer_remove=$4
[[ "$input" == *[![:space:]]* ]] || fail 'Enter a short purpose or a single URL.'
[[ -n "$rex" ]] || fail 'Rex is unavailable. Set REX_BIN_DIR or add rex to the server PATH.'
command -v jq >/dev/null || fail 'jq is required.'
[[ $(git rev-parse --is-inside-work-tree 2>/dev/null) == true ]] || fail 'The invoking terminal is outside a Git checkout.'

canonical_path() { (cd -- "$1" 2>/dev/null && pwd -P); }

# Read NUL-delimited records so Git leaves worktree paths unquoted.
worktree_path() {
  local field path=
  while IFS= read -r -d '' field; do
    case $field in
      'worktree '*)
        path=${field#worktree }
        if [[ -z "$1" ]]; then printf '%s\n' "$path"; return; fi ;;
      "branch refs/heads/$1") printf '%s\n' "$path"; return ;;
    esac
  done < <(git worktree list --porcelain -z 2>>"$log")
  return 1
}

primary=$(worktree_path '') && primary=$(canonical_path "$primary") ||
  fail 'Could not identify the primary checkout.'

trim_title() {
  printf '%s' "$1" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'
}

# Print a Unicode code point as UTF-8. Rejects NUL, surrogates, and values past U+10FFFF.
utf8_char() {
  local code=$1 bytes
  if (( code < 1 || (code >= 0xD800 && code <= 0xDFFF) || code > 0x10FFFF )); then
    return 1
  elif (( code < 0x80 )); then
    bytes=$(printf '\\%03o' "$code")
  elif (( code < 0x800 )); then
    bytes=$(printf '\\%03o\\%03o' $((0xC0 | code >> 6)) $((0x80 | (code & 0x3F))))
  elif (( code < 0x10000 )); then
    bytes=$(printf '\\%03o\\%03o\\%03o' $((0xE0 | code >> 12)) \
      $((0x80 | (code >> 6 & 0x3F))) $((0x80 | (code & 0x3F))))
  else
    bytes=$(printf '\\%03o\\%03o\\%03o\\%03o' $((0xF0 | code >> 18)) \
      $((0x80 | (code >> 12 & 0x3F))) $((0x80 | (code >> 6 & 0x3F))) $((0x80 | (code & 0x3F))))
  fi
  printf "$bytes"
}

# Decode HTML entities in one left-to-right pass, so `&amp;lt;` yields `&lt;`.
# Unknown or invalid entities stay as written.
decode_entities() {
  local rest=$1 out='' entity name decoded
  local pattern='&(#[0-9]{1,7}|#[xX][0-9A-Fa-f]{1,6}|[A-Za-z]+);'
  while [[ "$rest" =~ $pattern ]]; do
    entity=${BASH_REMATCH[0]}
    name=${BASH_REMATCH[1]}
    out+=${rest%%"$entity"*}
    rest=${rest#*"$entity"}
    case $name in
      amp) decoded='&' ;;
      lt) decoded='<' ;;
      gt) decoded='>' ;;
      quot) decoded='"' ;;
      apos) decoded="'" ;;
      nbsp) decoded=' ' ;;
      mdash) decoded='—' ;;
      ndash) decoded='–' ;;
      '#x'* | '#X'*) decoded=$(utf8_char $((16#${name:2}))) || decoded=$entity ;;
      '#'*) decoded=$(utf8_char $((10#${name:1}))) || decoded=$entity ;;
      *) decoded=$entity ;;
    esac
    out+=$decoded
  done
  printf '%s' "$out$rest"
}

# Print one curl config line. Secrets go to curl on stdin (`-K -`), never in argv.
# Line breaks would start a new config directive, so they are rejected.
curl_config_line() {
  [[ "$2" != *[$'\r\n']* ]] || return 1
  printf '%s = "%s"\n' "$1" "$(printf '%s' "$2" | sed 's/[\\"]/\\&/g')"
}

json_string() { jq -r "$2 | strings" 2>/dev/null <<<"$1"; }

ticket_id= ticket_title= ticket_body= pr_url= pr_branch= pr_repo= pr_head= missing_title=
resolve_url() {
  local url=$1 json='' from_api='' linear_slug='' config=''
  local linear='^https?://linear\.app/[^/]+/issue/([A-Za-z][A-Za-z0-9]*-[0-9]+)(/([^/?#]+))?([/?#].*)?$'
  local github='^https?://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/(issues|pull)/([0-9]+)([/?#].*)?$'
  local jira='^(https?://[A-Za-z0-9.-]+(:[0-9]+)?)/browse/([A-Za-z][A-Za-z0-9]*-[0-9]+)([/?#].*)?$'
  if [[ "$url" =~ $linear ]]; then
    ticket_id=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')
    linear_slug=${BASH_REMATCH[3]}
    if [[ -n "${LINEAR_API_KEY:-}" ]]; then
      config=$(curl_config_line header "Authorization: $LINEAR_API_KEY") &&
        json=$(printf '%s\n' "$config" | curl -fsS --max-time 10 -K - https://api.linear.app/graphql \
          -H 'Content-Type: application/json' \
          --data "$(jq -cn --arg id "$ticket_id" \
            '{query:"query($id:String!){issue(id:$id){title description}}",variables:{id:$id}}')" 2>/dev/null) ||
        json=''
      from_api=$(trim_title "$(json_string "$json" '.data.issue.title')")
      ticket_body=$(json_string "$json" '.data.issue.description')
    else
      missing_title='LINEAR_API_KEY is unavailable to the Rex server'
    fi
    ticket_title=${from_api:-$(printf '%s' "$linear_slug" | tr '-' ' ')}
  elif [[ "$url" =~ $github ]]; then
    local kind=${BASH_REMATCH[2]}
    pr_repo=${BASH_REMATCH[1]}
    ticket_id=${BASH_REMATCH[3]}
    if [[ "$kind" == pull ]]; then pr_url=$url; kind=pr; fi
    if command -v gh >/dev/null; then
      if [[ "$kind" == pr ]]; then
        json=$(gh pr view "$url" --json title,body,headRefName 2>/dev/null) || json=''
        pr_branch=$(json_string "$json" '.headRefName')
      else
        json=$(gh issue view "$url" --json title,body 2>/dev/null) || json=''
      fi
      ticket_title=$(json_string "$json" '.title')
      ticket_body=$(json_string "$json" '.body')
    else
      missing_title='gh is unavailable to the Rex server'
    fi
  elif [[ "$url" =~ $jira ]]; then
    local link_origin=${BASH_REMATCH[1]} jira_origin=${JIRA_ORIGIN:-}
    ticket_id=$(printf '%s' "${BASH_REMATCH[3]}" | tr '[:lower:]' '[:upper:]')
    jira_origin=${jira_origin%/}
    if [[ "$jira_origin" != https://* || "$link_origin" != "$jira_origin" ]]; then
      missing_title='The Jira link must match the HTTPS origin configured in JIRA_ORIGIN.'
    elif [[ -n "${JIRA_USER:-}" && -n "${JIRA_API_TOKEN:-}" ]]; then
      if config=$(curl_config_line user "$JIRA_USER:$JIRA_API_TOKEN"); then
        # Ignore curl's default config so it cannot change redirect or TLS behavior for this lookup.
        # The explicit stdin config carries only the credentials.
        json=$(printf '%s\n' "$config" | curl -q -fsS --max-time 10 -K - \
          "$jira_origin/rest/api/3/issue/$ticket_id?fields=summary,description" 2>/dev/null) || json=''
      else
        missing_title='JIRA_USER and JIRA_API_TOKEN must not contain line breaks.'
      fi
      ticket_title=$(json_string "$json" '.fields.summary')
      ticket_body=$(json_string "$json" '[.fields.description | .. | .text? | strings] | join(" ")')
    else
      missing_title='JIRA_USER and JIRA_API_TOKEN are unavailable to the Rex server'
    fi
  else
    ticket_title=$(curl -fsSL --max-time 10 --proto '=http,https' --proto-redir '=http,https' -- "$url" 2>/dev/null |
      awk 'BEGIN {RS="<"} tolower($0) ~ /^title([[:space:]][^>]*)?>/ && !found {
        sub(/^[^>]*>/, ""); print; found=1
      }') || ticket_title=''
    ticket_title=$(decode_entities "$ticket_title")
  fi
  ticket_title=$(trim_title "$ticket_title")
}

sanitize() {
  printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]' |
    LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40 | sed -E 's/-+$//'
}

make_slug() {
  local prompt output
  prompt='Generate a git branch slug for the work described below. Reply with exactly one line: a lowercase slug of 2 to 5 words joined by single hyphens, ASCII letters and digits only, at most 40 characters. No bullet or dash prefix, no quotes, no ticket ids, no explanation. If a ticket title is cryptic, use the context to restate the work in plain words.'
  if [[ -n "$ticket_title" ]]; then
    prompt="$prompt

Ticket title: $ticket_title"
  else
    prompt="$prompt

Purpose: $input"
  fi
  if [[ -n "$ticket_body" ]]; then
    prompt="$prompt
Context: $(trim_title "$ticket_body" | cut -c1-500)"
  fi

  if [[ -n "${WTP_SLUG_COMMAND:-}" ]]; then
    output=$(printf '%s\n' "$prompt" | /bin/bash -c "$WTP_SLUG_COMMAND" 2>/dev/null) || output=''
  else
    output=$(printf '%s\n' "$prompt" | swift "$plugin_root/slug.swift" 2>/dev/null) || output=''
  fi
  output=$(printf '%s\n' "$output" | sed -E 's/^[[:space:]`>*-]+//; s/[[:space:]`]+$//; /^$/d' | tail -n 1)
  output=$(sanitize "$output")
  if [[ -z "$output" ]]; then
    warn 'Slug backend returned no usable slug. Deriving it from the purpose.'
    output=$(sanitize "$(trim_title "${ticket_title:-$input}")")
  fi
  printf '%s\n' "$output"
}

branch_taken() {
  git show-ref --verify --quiet "refs/heads/$1" ||
    git show-ref --verify --quiet "refs/remotes/origin/$1"
}

default_base() {
  local default_ref ref
  default_ref=$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) || default_ref=
  for ref in "$default_ref" "refs/heads/${default_ref#refs/remotes/origin/}" refs/heads/main refs/heads/master HEAD; do
    if [[ -n "$ref" ]] && git rev-parse --verify --quiet "$ref^{commit}" >/dev/null; then
      printf '%s\n' "$ref"; return
    fi
  done
  return 1
}

# Git fallback must fetch the PR from the GitHub repository named in the URL.
fetch_pr_branch() {
  local origin pattern='^(https?://|ssh://(git@)?|git@)github\.com[/:]([^/]+/[^/]+)/?$'
  origin=$(git config --get remote.origin.url 2>/dev/null) || origin=
  [[ "$origin" =~ $pattern ]] || fail 'The pull request repository does not match origin.'
  local repo=${BASH_REMATCH[3]}
  [[ "$(printf '%s' "${repo%.git}" | tr '[:upper:]' '[:lower:]')" == \
     "$(printf '%s' "$pr_repo" | tr '[:upper:]' '[:lower:]')" ]] ||
    fail 'The pull request repository does not match origin.'
  branch=$pr_branch
  [[ "$branch" != -* ]] && git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 ||
    fail 'Could not resolve a valid pull request head branch. Check gh authentication.'

  # A separate ref gives each scaffold its own fetch result without changing FETCH_HEAD.
  local fetched_ref="refs/rex-wt-purpose/${log##*/}" local_head
  GIT_TERMINAL_PROMPT=0 git fetch --no-tags --no-prune --no-write-fetch-head --refmap= \
    origin "refs/pull/$ticket_id/head:$fetched_ref" >/dev/null 2>>"$log" ||
    fail 'Git could not fetch the pull request head from origin.'
  pr_head=$(git rev-parse --verify --quiet "$fetched_ref^{commit}") || pr_head=
  git update-ref -d "$fetched_ref" 2>>"$log" || warn 'Could not delete the temporary pull request ref.'
  [[ -n "$pr_head" ]] || fail 'Git could not resolve the fetched pull request commit.'

  if local_head=$(git rev-parse --verify --quiet "refs/heads/$branch^{commit}"); then
    [[ "$local_head" == "$pr_head" ]] ||
      fail "Local branch $branch differs from the pull request head. The existing branch was kept."
  else
    git branch -- "$branch" "$pr_head" >>"$log" 2>&1 ||
      fail 'Git could not create the pull request branch.'
  fi
}

create_checkout() {
  local result path= next_path number
  local base=HEAD
  if [[ -z "$pr_url" && "$base_mode" != current ]]; then
    base=$(default_base) || fail 'No base commit exists in this repository.'
  fi

  if command -v wt >/dev/null; then
    if [[ -n "$pr_url" ]]; then
      result=$(wt -C "$PWD" switch --no-cd --format=json "$pr_url" </dev/null 2>>"$log") ||
        fail 'Worktrunk could not switch to the pull request.'
      branch=$(json_string "$result" '.branch')
    else
      result=$(wt -C "$PWD" switch --create --no-cd --format=json --base "$base" "$branch" </dev/null 2>>"$log") ||
        fail 'Worktrunk could not create the worktree.'
      # Git makes a branch started from a remote-tracking ref track it. The new
      # branch has its own name, so it must not push to or pull from the base.
      if git config --get "branch.$branch.merge" >/dev/null; then
        git branch --unset-upstream -- "$branch" >>"$log" 2>&1 ||
          warn 'Could not remove the upstream Git set from the base branch.'
      fi
    fi
    path=$(json_string "$result" '.path')
    [[ -n "$path" ]] || path=$(worktree_path "$branch")
  else
    if [[ -n "$pr_url" ]]; then
      fetch_pr_branch
      path=$(worktree_path "$branch") || path=
      [[ -z "$path" || "$(canonical_path "$path")" != "$primary" ]] ||
        fail "The pull request branch $branch is checked out in the primary checkout. Switch the primary checkout to another branch and retry."
    fi
    if [[ -z "$path" ]]; then
      path="$primary.${branch//\//-}"
      next_path=$path
      number=2
      while [[ -e "$next_path" || -L "$next_path" ]]; do
        next_path="$path-$number"
        number=$((number + 1))
      done
      if [[ -n "$pr_url" ]]; then
        git worktree add -- "$next_path" "$branch" >>"$log" 2>&1 ||
          fail 'Git could not check out the pull request branch.'
      else
        git worktree add --no-track -b "$branch" -- "$next_path" "$base" >>"$log" 2>&1 ||
          fail 'Git could not create the worktree.'
      fi
      path=$next_path
    fi
  fi
  [[ -n "$branch" && -n "$path" ]] && checkout=$(canonical_path "$path") ||
    fail 'Could not identify the worktree checkout.'
  if [[ -n "$pr_head" ]]; then
    [[ $(git -C "$checkout" symbolic-ref --quiet HEAD 2>>"$log") == "refs/heads/$branch" &&
       $(git -C "$checkout" rev-parse --verify HEAD 2>>"$log") == "$pr_head" ]] ||
      fail 'The checkout no longer matches the pull request head. The checkout was kept.'
  fi
}

full_id() {
  [[ "$2" =~ ^$1:[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
}

terminal_path() {
  local session=$1 block=$2 result path
  result=$("$rex" api call -s "$session" com.superlogical.terminal.pwd \
    "$(jq -cn --arg id "$block" '{block_id: $id, args: {}}')" 2>/dev/null) || return 1
  path=$(json_string "$result" '.pwd')
  if [[ "$path" == file://* ]]; then
    path=${path#file://}
    [[ "$path" == */* && "$path" != *%00* ]] || return 1
    path="/${path#*/}"
    # Escape literal backslashes before decoding the URL's percent escapes.
    path=$(printf '%b' "$(printf '%s' "$path" | sed -E 's/\\/\\\\/g; s/%([0-9A-Fa-f]{2})/\\x\1/g')")
  fi
  [[ "$path" == /* ]] && canonical_path "$path"
}

primary_session() {
  local sessions session blocks block cwd root
  sessions=$("$rex" ls --json 2>>"$log") || return 1
  while IFS= read -r session; do
    full_id session "$session" || continue
    blocks=$("$rex" api call -s "$session" session.list_blocks 2>>"$log") || continue
    while IFS= read -r block; do
      full_id block "$block" || continue
      cwd=$(terminal_path "$session" "$block") || continue
      root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || continue
      if [[ "$(canonical_path "$root")" == "$primary" ]]; then
        printf '%s\n' "$session"
        return
      fi
    done < <(json_string "$blocks" '.blocks[].block_id')
  done < <(json_string "$sessions" '.sessions[].session_id')
  return 1
}

expand_command() {
  local remaining=$run token value quoted result=
  local placeholder='\{\{(branch|label|path)\}\}'
  while [[ "$remaining" =~ $placeholder ]]; do
    token=${BASH_REMATCH[0]}
    case ${BASH_REMATCH[1]} in
      branch) value=$branch ;;
      label) value=${branch#"$prefix"} ;;
      path) value=$checkout ;;
    esac
    # Shell syntax comes only from the configured template. Insert each value once.
    printf -v quoted '%q' "$value"
    result="$result${remaining%%"$token"*}$quoted"
    remaining=${remaining#*"$token"}
  done
  printf '%s%s' "$result" "$remaining"
}

publish_purpose() {
  local labels="$HOME/.local/state/rex/labels" file tmp source
  mkdir -p "$labels" || return 1
  file="$labels/$session.json"
  tmp=$(umask 077 && mktemp "$labels/.purpose.XXXXXX") || return 1
  source=$file
  if [[ ! -e "$file" && ! -L "$file" ]]; then source=/dev/null; fi
  if [[ "$source" == /dev/null ]]; then
    jq -cn --arg purpose "$purpose" '{purpose: $purpose}' >"$tmp"
  elif [[ -f "$source" && ! -L "$source" && -r "$source" ]]; then
    jq -cs --arg purpose "$purpose" \
      'if length == 1 and (.[0] | type) == "object" then .[0] + {purpose: $purpose} else error("expected one label object") end' \
      "$source" >"$tmp" 2>/dev/null
  else
    false
  fi && mv -f -- "$tmp" "$file" && return 0
  rm -f -- "$tmp"
  return 1
}

agent_block() {
  local block window
  block=$(json_string "$created" '.block_id // .block_ids[0]')
  if ! full_id block "$block"; then
    window=$(json_string "$created" '.window_id')
    local scope=(-s "$session")
    if full_id window "$window"; then scope+=(-w "$window"); fi
    block=$("$rex" block ls "${scope[@]}" -q --short=false 2>>"$log") || return 1
  fi
  full_id block "$block" || return 1
  printf '%s\n' "$block"
}

confirmed_exit() {
  local output status=0
  output=$("$rex" wait --json -s "$session" "$1" 2>>"$log") || status=$?
  jq -es --arg block "$1" --arg session "$session" --argjson status "$status" '
    length == 1 and (.[0] | (
      if .type == "session_event" and .payload.session_id == $session then .payload.event else . end |
      if .type == "block_event" and .payload.block_id == $block
         and .payload.creator_name == "com.superlogical.terminal"
         and .payload.name == "child_exited" then .payload.payload
      elif .type == null then .
      else {} end |
      .exit_code | type == "number" and . >= 0 and . == floor and (. % 256 == $status)
    ))
  ' >/dev/null 2>&1 <<<"$output"
}

case $input in
  http://*|https://*)
    [[ "$input" != *[[:space:]]* ]] || fail 'Enter a single URL or a short purpose.'
    resolve_url "$input"
    [[ -n "$ticket_title" || -n "$pr_url" ]] ||
      fail "Could not look up a title. ${missing_title:-The lookup returned no title.}" ;;
esac
purpose=${ticket_title:-$input}
prefix=${WTP_BRANCH_PREFIX-$(id -un)/}
branch= checkout=
if [[ -z "$pr_url" ]]; then
  slug=$(make_slug)
  [[ -n "$slug" ]] || fail 'Could not derive an ASCII slug from the purpose.'
  candidate="$prefix${ticket_id:+$ticket_id-}$slug"
  git check-ref-format --branch "$candidate" >/dev/null 2>&1 || fail 'The configured prefix produced an invalid branch name.'
  branch=$candidate
  suffix=2
  while branch_taken "$branch"; do
    branch="$candidate-$suffix"
    suffix=$((suffix + 1))
  done
fi
parent=$(primary_session) || parent=
create_checkout

keep=false
identity=
if [[ -n "$run" && "$offer_remove" == true ]]; then
  identity=$(/bin/bash "$plugin_root/cleanup.sh" --identity "$checkout" "$primary" "$branch") || identity=
  if [[ -n "$identity" ]]; then keep=true; fi
fi
new_args=(new "$branch" -c "$checkout" --json)
if [[ "$keep" == true ]]; then new_args+=(--keep-open); fi
if [[ -n "$run" ]]; then new_args+=(-- /bin/bash -c "$(expand_command)"); fi
created=$("$rex" "${new_args[@]}" 2>>"$log") || fail 'Rex could not open the worktree session. The checkout was kept.'
session=$(json_string "$created" '.session_id')
full_id session "$session" || fail 'Rex did not return a full session ID. The checkout was kept.'

published=true
publish_purpose || { warn 'Could not publish purpose metadata. The checkout was kept.'; published=false; }
if [[ -n "$parent" ]]; then
  "$rex" session move "$session" --after "$parent" >/dev/null 2>>"$log" ||
    warn 'Could not move the session after the primary checkout session.'
fi
if [[ "$keep" == true && "$published" == true ]]; then
  if block=$(agent_block) && confirmed_exit "$block"; then
    if /bin/bash "$plugin_root/cleanup.sh" --check "$checkout" "$primary" "$branch" "$identity" >>"$log" 2>&1; then
      "$rex" run -s "$session" -c "$checkout" --label 'Remove worktree?' -- \
        /bin/bash "$plugin_root/cleanup.sh" --prompt "$checkout" "$primary" "$branch" \
        "$identity" "$rex" "$session" "$block" "$log" >/dev/null 2>>"$log" ||
        warn 'Rex could not open the cleanup prompt. The checkout was kept.'
    fi
  else
    warn 'Could not confirm the command exited. The checkout was kept.'
  fi
fi
