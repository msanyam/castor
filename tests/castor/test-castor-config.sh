#!/usr/bin/env bash
# Tests for shared/castor-config (contract C2): reads the main checkout's
# .claude/castor.yaml. Every case runs in a temp git repo; no network.
# CASTOR_CONFIG overrides the script path, so a reconcile step can point it at
# a deliberately broken copy to prove the tests can fail.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CASTOR_CONFIG="${CASTOR_CONFIG:-$REPO_ROOT/shared/castor-config}"
FIXTURE="$SCRIPT_DIR/fixtures/castor.yaml"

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

# new_repo <name> [with-manifest]: temp git repo with one commit.
new_repo() {
  local repo="$TEST_ROOT/$1"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email "test@example.invalid"
  git -C "$repo" config user.name "test"
  git -C "$repo" config commit.gpgsign false
  printf 'x\n' > "$repo/seed.txt"
  git -C "$repo" add seed.txt
  git -C "$repo" commit -q -m seed
  if [ "${2:-}" = "with-manifest" ]; then
    mkdir -p "$repo/.claude"
    cp "$FIXTURE" "$repo/.claude/castor.yaml"
  fi
  printf '%s\n' "$repo"
}

# run_in <dir> <args...>: sets OUT (stdout) and RC.
run_in() {
  local dir="$1"
  shift
  RC=0
  OUT="$(cd "$dir" && "$CASTOR_CONFIG" "$@" 2>/dev/null)" || RC=$?
}

expect() { # <label> <expected-out> <expected-rc>
  if [ "$OUT" = "$2" ] && [ "$RC" -eq "$3" ]; then
    pass "$1"
  else
    fail "$1 (rc=$RC, want $3; out=[$OUT], want [$2])"
  fi
}

echo "castor-config"

if [ ! -x "$CASTOR_CONFIG" ]; then
  fail "shared/castor-config exists and is executable"
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  exit 1
fi
pass "shared/castor-config exists and is executable"

REPO="$(new_repo main_repo with-manifest)"

run_in "$REPO" get base_branch
expect "test_get_scalar_returns_value" "main" 0

run_in "$REPO" list verify
expect "test_list_flow_list_returns_trimmed_unquoted_items" "$(printf 'npm test\nnpm run lint')" 0

run_in "$REPO" list worktree.seed_files
expect "test_list_dotted_key_returns_two_lines" "$(printf '.env\n.claude/settings.local.json')" 0

run_in "$REPO" get worktree.setup
expect "test_get_dotted_scalar_returns_value" "scripts/worktree-extra.sh" 0

run_in "$REPO" list worktree.install
expect "test_list_dotted_key_single_item" "touch .installed" 0

run_in "$REPO" get nope
expect "test_get_absent_key_prints_nothing_exit_0" "" 0

run_in "$REPO" get worktree.nope
expect "test_get_absent_dotted_key_prints_nothing_exit_0" "" 0

run_in "$REPO" get reviewers
expect "test_get_block_key_reviewers_exits_2" "" 2

run_in "$REPO" get worktree
expect "test_get_block_key_worktree_exits_2" "" 2

run_in "$REPO" list writers
expect "test_list_block_key_writers_exits_2" "" 2

run_in "$REPO"
expect "test_no_args_exits_2" "" 2

NOMANIFEST="$(new_repo no_manifest)"
run_in "$NOMANIFEST" get base_branch
expect "test_get_no_manifest_file_prints_nothing_exit_0" "" 0
run_in "$NOMANIFEST" list verify
expect "test_list_no_manifest_file_prints_nothing_exit_0" "" 0

NOTREPO="$TEST_ROOT/not_a_repo"
mkdir -p "$NOTREPO"
run_in "$NOTREPO" get base_branch
expect "test_get_outside_git_repo_exits_2" "" 2

# A linked worktree must read the main checkout's manifest, never its own:
# the manifest holds shell that setup runs, so a PR worktree must not supply it.
git -C "$REPO" worktree add -q "$TEST_ROOT/linked" -b linked-branch 2>/dev/null
mkdir -p "$TEST_ROOT/linked/.claude"
printf 'version: 1\nbase_branch: evil\n' > "$TEST_ROOT/linked/.claude/castor.yaml"
run_in "$TEST_ROOT/linked" get base_branch
expect "test_get_linked_worktree_reads_main_checkout_manifest" "main" 0
mkdir -p "$TEST_ROOT/linked/sub"
run_in "$TEST_ROOT/linked/sub" get base_branch
expect "test_get_linked_worktree_subdir_reads_main_checkout_manifest" "main" 0

# repo_with <name> <manifest text>: temp repo whose manifest is the given text.
repo_with() {
  local repo
  repo="$(new_repo "$1")"
  mkdir -p "$repo/.claude"
  printf '%s' "$2" > "$repo/.claude/castor.yaml"
  printf '%s\n' "$repo"
}

R="$(repo_with blocklist $'c:\n  - agent: k\n    when: w\n')"
run_in "$R" get c.when
expect "test_get_block_list_child_key_prints_nothing_exit_0" "" 0

R="$(repo_with grandchild $'w:\n  deep:\n    s: 1\n  s: 2\n')"
run_in "$R" get w.s
expect "test_get_grandchild_key_does_not_match_returns_child_value" "2" 0

R="$(repo_with crlf $'version: 1\r\nd: v\r\n')"
run_in "$R" get d
expect "test_get_crlf_manifest_strips_carriage_return" "v" 0

R="$(repo_with comment $'e: v # note\nf: [a, b] # note\n')"
run_in "$R" get e
expect "test_get_inline_comment_is_stripped" "v" 0
run_in "$R" list f
expect "test_list_inline_comment_is_stripped" "$(printf 'a\nb')" 0

R="$(repo_with emptylist $'g: []\n')"
run_in "$R" list g
expect "test_list_empty_flow_list_prints_nothing_exit_0" "" 0

run_in "$REPO" get ""
expect "test_get_empty_key_exits_2" "" 2

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
