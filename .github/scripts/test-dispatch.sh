#!/usr/bin/env bash
# Offline tests for dispatch.sh. Run from the repository root.
set -uo pipefail
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
echo '{"authorized":["Owner"],"control_pr":2}' > "$t/cfg.json"
sha=aaaaaaaabbbbbbbbccccccccddddddddeeeeeeee
fail=0
check() { # name expected event json [commit message]
  echo "$4" > "$t/ev.json"
  out=$(DRY_RUN=1 DISPATCH_CONFIG="$t/cfg.json" GITHUB_EVENT_PATH="$t/ev.json" GITHUB_REPOSITORY=o/r \
    GITHUB_EVENT_NAME="$3" TEST_HEAD_SHA=$sha TEST_COMMIT_MSG="${5:-work}" bash .github/scripts/dispatch.sh 2>&1)
  if grep -q "$2" <<<"$out"; then echo "ok   $1"; else echo "FAIL $1: $out"; fail=1; fi
}
pr() { # author sender action [jq patch]
  jq -nc --arg a "$1" --arg s "$2" --arg x "$3" --arg h $sha \
    '{action:$x,sender:{login:$s},pull_request:{number:7,draft:false,body:"do it",user:{login:$a},labels:[],head:{sha:$h}}}' | jq -c "${4:-.}"
}
cm() { # author sender body [jq patch]
  jq -nc --arg a "$1" --arg s "$2" --arg b "$3" \
    '{action:"created",sender:{login:$s},comment:{id:9,body:$b},issue:{number:7,state:"open",body:"x",user:{login:$a},labels:[],pull_request:{}}}' | jq -c "${4:-.}"
}
P=pull_request_target; C=issue_comment
check "owner PR"                 "^DISPATCH" $P "$(pr owner Owner opened)"
check "stranger PR"              "SKIP: unauthorized" $P "$(pr eve eve opened)"
check "stranger pushes to owner PR" "SKIP: unauthorized" $P "$(pr Owner eve synchronize)"
check "draft"                    "SKIP: draft" $P "$(pr Owner Owner opened '.pull_request.draft=true')"
check "result PR by label"       "SKIP: result" $P "$(pr Owner Owner opened '.pull_request.labels=[{name:"agent:result"}]')"
check "result PR by marker"      "SKIP: result" $P "$(pr Owner Owner opened '.pull_request.body="<!-- agent:no-dispatch -->"')"
check "control PR"               "SKIP: control" $P "$(pr Owner Owner opened '.pull_request.number=2')"
check "new commits"              "^DISPATCH" $P "$(pr Owner Owner synchronize)"
check "agent commit"             "SKIP: agent commit" $P "$(pr Owner Owner synchronize)" $'work\n\nAgent-Dispatch: skip'
check "body edit"                "^DISPATCH" $P "$(pr Owner Owner edited '.changes={body:{from:"a"}}')"
check "null body"                "^DISPATCH" $P "$(pr Owner Owner opened '.pull_request.body=null')"
check "owner comment"            "^DISPATCH" $C "$(cm Owner Owner 'please retry')"
check "owner comment on result PR" "^DISPATCH" $C "$(cm Owner Owner 'change X' '.issue.labels=[{name:"agent:result"}]')"
check "stranger comment"         "SKIP: comment from" $C "$(cm Owner eve hi)"
check "agent comment"            "SKIP: agent comment" $C "$(cm Owner Owner 'done <!-- agent:no-dispatch -->')"
check "closed PR comment"        "SKIP: PR is closed" $C "$(cm Owner Owner hi '.issue.state="closed"')"
check "third-party PR, plain comment" "SKIP: third-party" $C "$(cm eve Owner 'looks nice')"
check "third-party PR, approved" "^DISPATCH" $C "$(cm eve Owner '/agent run aaaaaaaa')"
check "third-party PR, stale approval" "SKIP: approved commit" $C "$(cm eve Owner '/agent run 1234567')"
check "third-party PR, self-approval" "SKIP: comment from" $C "$(cm eve eve '/agent run aaaaaaaa')"
exit $fail
