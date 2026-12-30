#!/usr/bin/env bash
#
# claudeview-push-test.sh — runs the hook on payloads like Claude Code's and
# checks what it writes, logs and exits with. Run by `make check`; standalone:
# hooks/claudeview-push-test.sh

set -euo pipefail

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/claudeview-push"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
failures=0

fail() {
  printf 'FAIL %s: %s\n' "$scenario" "$1" >&2
  failures=$((failures + 1))
}

# Begin a scenario with an empty viewer directory and log.
scenario() {
  scenario="$1"
  rm -rf "$root/viewer" "$root/push.log"
}

# Run the hook on a payload. The scenario may put a PATH or directory of its own
# in front, as in `CLAUDEVIEW_DIR=... push plan "$payload"`.
push() {
  local mode="$1" payload="$2" status=0
  printf '%s' "$payload" |
    env -u CLAUDEVIEW_URL -u CLAUDEVIEW_MIN_CHARS -u CLAUDEVIEW_SID_CHARS \
      CLAUDEVIEW_DIR="${CLAUDEVIEW_DIR:-$root/viewer}" CLAUDEVIEW_LOG="$root/push.log" \
      "$hook" "$mode" 2>/dev/null || status=$?
  [ "$status" -eq 0 ] || fail "exited $status"
}

expect_log() {
  grep -q -- "$1" "$root/push.log" 2>/dev/null || fail "no '$1' in the log"
}

expect_document() {
  local name="$1" expected="$2"
  [ "$(cat "$root/viewer/$name.md" 2>/dev/null)" = "$expected" ] || fail "wrong or missing $name"
}

# Counts dotted files too, so a temporary file left behind is noticed.
expect_file_count() {
  local actual=0
  [ ! -d "$root/viewer" ] || actual="$(find "$root/viewer" -type f | wc -l)"
  [ "$actual" -eq "$1" ] || fail "expected $1 files, found $actual"
}

plan_payload() {
  jq -n --arg cwd "$root/notes" --arg plan "$1" \
    '{cwd: $cwd, session_id: "abcd-1234", tool_input: {plan: $plan}}'
}

reply_payload() {
  jq -n --arg cwd "$root/notes" --arg reply "$1" \
    '{cwd: $cwd, session_id: "abcd-1234", last_assistant_message: $reply}'
}

mkdir "$root/notes"

scenario 'a plan is written'
push plan "$(plan_payload '# The plan')"
expect_document 'notes~abcd~plan' '# The plan'
expect_file_count 1
expect_log 'written'

scenario 'an empty plan is skipped'
push plan "$(plan_payload '')"
expect_file_count 0
expect_log 'skip'

long_reply="$(printf 'A sentence of the reply.\n%.0s' {1..10})"

scenario 'a long reply is written'
push last-message "$(reply_payload "$long_reply")"
expect_document 'notes~abcd~reply' "$long_reply"
expect_file_count 1
expect_log 'written'

scenario 'a summary Claude wrote is left alone'
mkdir "$root/viewer"
echo 'Written by Claude' >"$root/viewer/notes~abcd~summary.md"
push last-message "$(reply_payload "$long_reply")"
expect_document 'notes~abcd~summary' 'Written by Claude'
expect_document 'notes~abcd~reply' "$long_reply"

scenario 'a short reply is skipped'
push last-message "$(reply_payload 'Done.')"
expect_file_count 0
expect_log 'skip: below-min'

scenario 'a payload without a reply is skipped'
push last-message '{"session_id": "abcd-1234"}'
expect_file_count 0
expect_log 'skip: empty'

scenario 'a payload that is not JSON'
push plan 'not json'
expect_file_count 0
expect_log 'failed'

scenario 'a target directory that cannot be created'
touch "$root/a-file"
CLAUDEVIEW_DIR="$root/a-file/viewer" push plan "$(plan_payload '# The plan')"
expect_log 'failed'

# Exit code 2 from a hook would make Claude Code block the plan or the end of
# the turn; 127 is what a missing jq gives.
mkdir "$root/bin"
for status in 2 127; do
  scenario "jq exits with $status"
  printf '#!/bin/sh\nexit %s\n' "$status" >"$root/bin/jq"
  chmod +x "$root/bin/jq"
  payload="$(plan_payload '# The plan')"
  PATH="$root/bin:$PATH" push plan "$payload"
  expect_log "failed (exit $status)"
done

[ "$failures" -eq 0 ] && echo 'claudeview-push: every scenario as expected'
