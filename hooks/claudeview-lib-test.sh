#!/usr/bin/env bash
#
# claudeview-lib-test.sh — checks the session keys in claudeview-lib.sh against
# real git layouts. Run by `make check`; standalone: hooks/claudeview-lib-test.sh

set -euo pipefail

# shellcheck source=hooks/claudeview-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/claudeview-lib.sh"

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
failures=0

expect_key() {
  local layout="$1" expected="$2" actual
  shift 2
  actual="$(cv_session_key "$@")"
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL %s: expected %s, got %s\n' "$layout" "$expected" "$actual" >&2
    failures=$((failures + 1))
  fi
}

# Git hooks export GIT_DIR and friends, which would redirect every command below
# at the repository being committed to.
unset "${!GIT_@}"

git init -q -b main "$root/my repo"
git -C "$root/my repo" -c user.name=test -c user.email=test@localhost \
  commit -q --allow-empty -m 'Start'
expect_key 'ordinary repo, name cleaned' 'my_repo~main' "$root/my repo"

git -C "$root/my repo" worktree add -q -b feature/x "$root/tree"
expect_key 'linked worktree, branch cleaned' 'my_repo~feature_x' "$root/tree"

git -C "$root/tree" checkout -q --detach
expect_key 'detached HEAD' 'my_repo~detached' "$root/tree"

git clone -q --bare "$root/my repo" "$root/shared.git"
git -C "$root/shared.git" worktree add -q "$root/shared-main" main
expect_key 'worktree of a bare repo' 'shared~main' "$root/shared-main"

git clone -q --bare "$root/my repo" "$root/project/.bare"
git -C "$root/project/.bare" worktree add -q "$root/project/main" main
expect_key 'worktree of a .bare layout' 'project~main' "$root/project/main"

mkdir "$root/notes"
expect_key 'outside git' 'notes' "$root/notes"
expect_key 'outside git, with a session id' 'notes~abc123' "$root/notes" abc123

[ "$failures" -eq 0 ] && echo 'claudeview-lib: all session keys as expected'
