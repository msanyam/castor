#!/usr/bin/env bash
# Tests for shared/base-branch: prints the manifest's base_branch, else the
# branch origin/HEAD points at minus the first "origin/"; exit 1 with a message
# naming both sources when neither exists. Every case runs in a temp clone of a
# temp bare origin; no network, nothing mocked.
# BASE_BRANCH overrides the script path, so a reconcile step can point it at a
# deliberately broken copy to prove the tests can fail.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BASE_BRANCH="${BASE_BRANCH:-$REPO_ROOT/shared/base-branch}"

PASSES=0
FAILURES=0
pass() { echo "  [PASS] $1"; PASSES=$((PASSES + 1)); }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

# Two steps and a sanity check before the trap: a failed mktemp must never
# leave the EXIT trap pointing at the repo root.
RAW_ROOT="$(mktemp -d)" || { echo "mktemp -d failed" >&2; exit 1; }
[ -n "$RAW_ROOT" ] && [ -d "$RAW_ROOT" ] || { echo "bad temp root" >&2; exit 1; }
TEST_ROOT="$(cd "$RAW_ROOT" && pwd -P)"
case "$TEST_ROOT" in "" | "/" | "$REPO_ROOT") echo "unsafe temp root" >&2; exit 1 ;; esac
trap 'rm -rf "$TEST_ROOT"' EXIT

# new_clone <name>: bare origin whose default branch is main, plus a clone of
# it. Prints the clone path. origin/HEAD in the clone points at origin/main.
new_clone() {
  local origin="$TEST_ROOT/$1.origin.git" seed="$TEST_ROOT/$1.seed" clone="$TEST_ROOT/$1"
  git init -q --bare "$origin"
  git -C "$origin" symbolic-ref HEAD refs/heads/main
  git init -q "$seed"
  git -C "$seed" config user.email "test@example.invalid"
  git -C "$seed" config user.name "test"
  git -C "$seed" config commit.gpgsign false
  printf 'x\n' > "$seed/seed.txt"
  git -C "$seed" add seed.txt
  git -C "$seed" commit -q -m seed
  git -C "$seed" push -q "$origin" HEAD:refs/heads/main
  git clone -q "$origin" "$clone" 2>/dev/null
  git -C "$clone" config user.email "test@example.invalid"
  git -C "$clone" config user.name "test"
  git -C "$clone" config commit.gpgsign false
  printf '%s\n' "$clone"
}

# write_manifest <repo> <base_branch>: untracked manifest in the checkout.
write_manifest() {
  mkdir -p "$1/.claude"
  printf 'version: 1\nbase_branch: %s\n' "$2" > "$1/.claude/castor.yaml"
}

# run_in <dir>: sets OUT (stdout), ERR (stderr) and RC.
run_in() {
  local dir="$1" errfile="$TEST_ROOT/stderr.txt"
  RC=0
  OUT="$(cd "$dir" && "$BASE_BRANCH" 2>"$errfile")" || RC=$?
  ERR="$(cat "$errfile")"
}

expect_out() { # <label> <expected-out> <expected-rc>
  if [ "$OUT" = "$2" ] && [ "$RC" -eq "$3" ]; then
    pass "$1"
  else
    fail "$1 (rc=$RC, want $3; out=[$OUT], want [$2]; err=[$ERR])"
  fi
}

echo "base-branch"

if [ ! -x "$BASE_BRANCH" ]; then
  fail "shared/base-branch exists and is executable"
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  exit 1
fi
pass "shared/base-branch exists and is executable"

# The manifest names develop while origin/HEAD says main: the manifest wins.
R="$(new_clone manifest_wins)"
write_manifest "$R" develop
run_in "$R"
expect_out "test_base_branch_manifest_value_wins" "develop" 0

# No manifest: fall back to the branch origin/HEAD points at.
R="$(new_clone fallback)"
run_in "$R"
expect_out "test_base_branch_falls_back_to_origin_head" "main" 0

# origin/HEAD -> origin/release/2026 must print release/2026, not 2026 or
# origin/release/2026: strip only the first "origin/".
R="$(new_clone slash)"
git -C "$R" push -q origin HEAD:refs/heads/release/2026
git -C "$R" fetch -q origin
git -C "$R" remote set-head origin release/2026
run_in "$R"
expect_out "test_base_branch_strips_only_first_origin" "release/2026" 0

# Neither source: exit 1 and stderr names both sources and the next step.
R="$(new_clone neither)"
git -C "$R" remote set-head origin -d >/dev/null
run_in "$R"
WANT_ERR="base-branch: no base_branch in .claude/castor.yaml and origin/HEAD is unset; set one or pass a base explicitly"
if [ "$RC" -eq 1 ] && [ -z "$OUT" ] && case "$ERR" in *"origin/HEAD is unset"*) true ;; *) false ;; esac; then
  pass "test_base_branch_neither_source_exits_1"
else
  fail "test_base_branch_neither_source_exits_1 (rc=$RC, want 1; out=[$OUT], want empty; err=[$ERR])"
fi
if [ "$ERR" = "$WANT_ERR" ]; then
  pass "test_base_branch_neither_source_message_names_both_sources"
else
  fail "test_base_branch_neither_source_message_names_both_sources (err=[$ERR], want [$WANT_ERR])"
fi

# A linked worktree must read the main checkout's manifest, never its own:
# the PR worktree's manifest is untrusted. Give the worktree a decoy.
R="$(new_clone linked)"
write_manifest "$R" develop
git -C "$R" worktree add -q "$TEST_ROOT/linked-wt" -b linked-branch 2>/dev/null
write_manifest "$TEST_ROOT/linked-wt" evil
run_in "$TEST_ROOT/linked-wt"
expect_out "test_base_branch_from_linked_worktree_reads_main_manifest" "develop" 0

# A castor-config failure (base_branch is a block) must surface as exit 1 with its
# own stderr, not fall through to origin/HEAD: origin/HEAD is set here, so a
# passthrough turned into "|| true" would print main and exit 0.
R="$(new_clone block)"
write_manifest "$R" "$(printf '\n  x: 1')"
run_in "$R"
if [ "$RC" -eq 1 ] && [ -z "$OUT" ] \
    && case "$ERR" in *"is a block"*) true ;; *) false ;; esac \
    && case "$ERR" in *"origin/HEAD is unset"*) false ;; *) true ;; esac; then
  pass "test_base_branch_castor_config_failure_exits_1_with_its_stderr"
else
  fail "test_base_branch_castor_config_failure_exits_1_with_its_stderr (rc=$RC, want 1; out=[$OUT], want empty; err=[$ERR])"
fi

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
