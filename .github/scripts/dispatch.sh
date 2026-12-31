#!/usr/bin/env bash
# Decides whether a PR event is an authorized task and, if so, posts one comment
# on the control PR. Only validated fields are forwarded, never PR text.
# DRY_RUN=1 prints the decision instead of writing to GitHub.
set -euo pipefail

cfg="${DISPATCH_CONFIG:-.github/agent-dispatch.json}"
ev="$GITHUB_EVENT_PATH"
api="repos/$GITHUB_REPOSITORY"
marker='agent:no-dispatch'

e() { jq -r "$1 // \"\"" "$ev"; }
skip() { echo "SKIP: $1"; exit 0; }
is_authorized() {
  jq -e --arg u "$1" '.authorized | map(ascii_downcase) | index($u | ascii_downcase) != null' "$cfg" >/dev/null
}
add_label() {
  if [ -n "${DRY_RUN:-}" ]; then echo "LABEL: $1"; return; fi
  gh api "$api/issues/$pr/labels" -f "labels[]=$1" --silent
}

control=$(jq -r .control_pr "$cfg")
sender=$(e .sender.login)
action=$(e .action)
comment_id=""

if [ "$GITHUB_EVENT_NAME" = issue_comment ]; then
  obj=.issue
  pr=$(e .issue.number)
else
  obj=.pull_request
  pr=$(e .pull_request.number)
fi
[ "$pr" != "$control" ] || skip "control PR"

author=$(e "$obj.user.login")
is_result=$(jq -r "[$obj.labels[]?.name] | index(\"agent:result\") != null" "$ev")
if jq -e "($obj.body // \"\") | contains(\"$marker\")" "$ev" >/dev/null; then is_result=true; fi
# Hash of the instructions as they were when the event fired.
body_sha=$(jq -j "$obj.body // \"\"" "$ev" | sha256sum | cut -d' ' -f1)

if [ "$GITHUB_EVENT_NAME" = issue_comment ]; then
  is_authorized "$sender" || skip "comment from unauthorized user"
  if jq -e ".comment.body | contains(\"$marker\")" "$ev" >/dev/null; then skip "agent comment"; fi
  [ "$(e .issue.state)" = open ] || skip "PR is closed"
  comment_id=$(e .comment.id)
  head_sha=${TEST_HEAD_SHA:-$(gh api "$api/pulls/$pr" --jq .head.sha)}
  if ! is_authorized "$author"; then
    # Third-party PR: an authorized user must approve one exact commit.
    want=$(jq -r '.comment.body | capture("^/agent run (?<s>[0-9a-f]{7,40})\\s*$").s // ""' "$ev" || true)
    [ -n "$want" ] || skip "third-party PR without '/agent run <sha>'"
    [[ "$head_sha" == "$want"* ]] || skip "approved commit is not the current head"
  fi
  kind=comment
else
  [ "$is_result" = false ] || skip "result PR"
  [ "$(e .pull_request.draft)" != true ] || skip "draft"
  if ! is_authorized "$author" || ! is_authorized "$sender"; then
    add_label agent:needs-approval
    skip "unauthorized author or sender"
  fi
  head_sha=$(e .pull_request.head.sha)
  if [ "$action" = edited ]; then
    jq -e '.changes | has("body") or has("title") or has("base")' "$ev" >/dev/null || skip "irrelevant edit"
  fi
  if [ "$action" = synchronize ]; then
    msg=${TEST_COMMIT_MSG:-$(gh api "$api/commits/$head_sha" --jq .commit.message)}
    if grep -q '^Agent-Dispatch: skip$' <<<"$msg"; then skip "agent commit"; fi
  fi
  kind=$action
fi

key=$(printf '%s|%s|%s|%s' "$pr" "$head_sha" "$body_sha" "$comment_id" | sha256sum | cut -c1-16)
payload=$(jq -nc --argjson pr "$pr" --arg kind "$kind" --arg author "$author" --arg sender "$sender" \
  --arg head_sha "$head_sha" --arg body_sha256 "$body_sha" --arg comment_id "$comment_id" --arg key "$key" \
  '{pr:$pr,kind:$kind,author:$author,sender:$sender,head_sha:$head_sha,body_sha256:$body_sha256,comment_id:$comment_id,key:$key}')

if [ -n "${DRY_RUN:-}" ]; then echo "DISPATCH: $payload"; exit 0; fi

if gh api --paginate "$api/issues/$control/comments?per_page=100" \
    --jq '.[] | select(.user.login == "github-actions[bot]") | .body' | grep -qF "\"key\":\"$key\""; then
  skip "already dispatched ($key)"
fi
# The control PR stays locked so outsiders cannot wake the dispatcher. The bot
# cannot comment on a locked PR either, so unlock only for the moment of posting.
relock() { gh api -X PUT "$api/issues/$control/lock" -f lock_reason=resolved --silent; }
trap relock EXIT
body=$(printf 'AGENT_TASK #%s (%s)\n```json\n%s\n```' "$pr" "$kind" "$payload")
posted=""
for _ in 1 2 3; do # a concurrent run may relock between the two calls
  gh api -X DELETE "$api/issues/$control/lock" --silent || true
  if gh api "$api/issues/$control/comments" --silent -f body="$body"; then posted=1; break; fi
  sleep 2
done
[ -n "$posted" ] || { echo "could not post to control PR"; exit 1; }
add_label agent:queued
echo "DISPATCH: $payload"
