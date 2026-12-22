#!/usr/bin/env bash
# Tests for shared/castor-config, defined by its header comment and by
# `skills/castor-init/SKILL.md` `## The manifest`: reads the main checkout's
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

# run_in_err <dir> <args...>: like run_in, but also captures stderr into ERR.
run_in_err() {
  local dir="$1"
  shift
  RC=0
  ERR_FILE="$TEST_ROOT/stderr.out"
  OUT="$(cd "$dir" && "$CASTOR_CONFIG" "$@" 2>"$ERR_FILE")" || RC=$?
  ERR="$(cat "$ERR_FILE")"
}

expect_err() { # <label> <substring the stderr must contain>
  case "$ERR" in
    *"$2"*) pass "$1" ;;
    *) fail "$1 (stderr=[$ERR], want it to contain [$2])" ;;
  esac
}

expect_no_err() { # <label>
  if [ -z "$ERR" ]; then
    pass "$1"
  else
    fail "$1 (stderr=[$ERR], want empty)"
  fi
}

# Quoted values: a comma or a "#" inside quotes is data, not a separator or comment.
R="$(repo_with quotedcomma $'w:\n  install: ["a, b", c]\n')"
run_in "$R" list w.install
expect "test_list_quoted_comma_item_stays_one_item" "$(printf 'a, b\nc')" 0

R="$(repo_with hashinquotes $'k: "x # y"\n')"
run_in "$R" get k
expect "test_get_hash_inside_quotes_is_kept" "x # y" 0

R="$(repo_with singlequoted $'k: \'v\'\n')"
run_in "$R" get k
expect "test_get_single_quoted_scalar_is_unquoted" "v" 0

R="$(repo_with listscalar $'k: v\n')"
run_in "$R" list k
expect "test_list_on_scalar_prints_the_scalar" "v" 0

# Indentation under the target block: a sibling that is shallower than the first
# child, or mixes tabs and spaces differently, used to read as an absent key.
# Each error row has a positive twin: the same shape, consistently indented.
INDENT_MSG="inconsistent indentation under 'w' at line 3"

R="$(repo_with indent_shallower $'w:\n    a: 1\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_shallower_sibling_exits_2" "" 2
expect_err "test_get_shallower_sibling_names_block_and_line" "$INDENT_MSG"
expect_err "test_get_shallower_sibling_names_manifest_file" "castor.yaml"
expect_err "test_get_shallower_sibling_says_indent" "indent"

R="$(repo_with indent_shallower_ok $'w:\n    a: 1\n    b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_consistent_four_space_siblings_returns_value" "2" 0
expect_no_err "test_get_consistent_four_space_siblings_prints_no_error"

R="$(repo_with indent_tab_shorter $'w:\n  a: 1\n\tb: 2\n')"
run_in_err "$R" get w.b
expect "test_get_tab_after_two_spaces_shorter_exits_2" "" 2
expect_err "test_get_tab_after_two_spaces_shorter_names_block_and_line" "$INDENT_MSG"
expect_err "test_get_tab_after_two_spaces_shorter_names_manifest_file" "castor.yaml"
expect_err "test_get_tab_after_two_spaces_shorter_says_indent" "indent"

R="$(repo_with indent_tab_shorter_ok $'w:\n\ta: 1\n\tb: 2\n')"
run_in_err "$R" get w.b
expect "test_get_consistent_single_tab_siblings_returns_value" "2" 0
expect_no_err "test_get_consistent_single_tab_siblings_prints_no_error"

R="$(repo_with indent_tab_same_len $'w:\n  a: 1\n\t\tb: 2\n')"
run_in_err "$R" get w.b
expect "test_get_two_tabs_after_two_spaces_same_length_exits_2" "" 2
expect_err "test_get_two_tabs_after_two_spaces_same_length_names_block_and_line" "$INDENT_MSG"
expect_err "test_get_two_tabs_after_two_spaces_same_length_names_manifest_file" "castor.yaml"
expect_err "test_get_two_tabs_after_two_spaces_same_length_says_indent" "indent"

R="$(repo_with indent_tab_same_len_ok $'w:\n\t\ta: 1\n\t\tb: 2\n')"
run_in_err "$R" get w.b
expect "test_get_consistent_two_tab_siblings_returns_value" "2" 0
expect_no_err "test_get_consistent_two_tab_siblings_prints_no_error"

# First child is a block-list item: the check is skipped (those lines were
# ignored before, and must not start raising). Recorded against HEAD's script:
# stdout empty, stderr empty, rc 0.
R="$(repo_with indent_blocklist_first $'w:\n  - a\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_block_list_item_first_child_skips_indent_check" "" 0
expect_no_err "test_get_block_list_item_first_child_prints_no_error"

# A deeper line (grandchild) is ignored, not an indentation error.
R="$(repo_with indent_deeper $'w:\n  a:\n    deep: 1\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_deeper_grandchild_is_ignored_returns_sibling" "2" 0
expect_no_err "test_get_deeper_grandchild_is_ignored_prints_no_error"

# False-error guard: valid manifests that must NOT get the indentation error. A
# false error here would break every castor script that reads the manifest, so
# every row asserts rc 0, the exact value, and EMPTY stderr.

# (a) A comment line at a shallower indent than the children, between children.
R="$(repo_with ok_comment_indent2 $'w:\n    a: 1\n  # shallower note\n    b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_shallower_comment_between_children_returns_value" "2" 0
expect_no_err "test_get_shallower_comment_between_children_prints_no_error"

R="$(repo_with ok_comment_col0 $'w:\n  a: 1\n# column zero note\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_column_zero_comment_between_children_returns_value" "2" 0
expect_no_err "test_get_column_zero_comment_between_children_prints_no_error"

# (b) Blank lines between children, including a whitespace-only line that is
# shallower than the children.
R="$(repo_with ok_blank_lines $'w:\n  a: 1\n\n \n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_blank_lines_between_children_returns_value" "2" 0
expect_no_err "test_get_blank_lines_between_children_prints_no_error"

# (c) CRLF line endings throughout a block: the CR must not leak into the value.
R="$(repo_with ok_crlf_block $'w:\r\n  a: 1\r\n  b: 2\r\n  l: [x, y]\r\n')"
run_in_err "$R" get w.b
expect "test_get_crlf_block_child_returns_value_without_carriage_return" "2" 0
expect_no_err "test_get_crlf_block_child_prints_no_error"
run_in_err "$R" list w.l
expect "test_list_crlf_block_flow_list_returns_items_without_carriage_return" "$(printf 'x\ny')" 0
expect_no_err "test_list_crlf_block_flow_list_prints_no_error"

# (d) Target block last in the file, no trailing newline.
R="$(repo_with ok_no_trailing_newline $'version: 1\nw:\n  a: 1\n  b: 2')"
run_in_err "$R" get w.b
expect "test_get_last_block_without_trailing_newline_returns_last_child" "2" 0
expect_no_err "test_get_last_block_without_trailing_newline_prints_no_error"
run_in_err "$R" get w.a
expect "test_get_last_block_without_trailing_newline_returns_first_child" "1" 0
expect_no_err "test_get_last_block_without_trailing_newline_first_child_prints_no_error"

# (e) A wider-indented continuation line under a key (no colon, then with one):
# deeper than the children, so it is ignored, not an indentation error.
R="$(repo_with ok_continuation $'w:\n  a: 1\n      more text for a\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_wider_continuation_line_returns_next_sibling" "2" 0
expect_no_err "test_get_wider_continuation_line_prints_no_error"
run_in_err "$R" get w.a
expect "test_get_wider_continuation_line_leaves_key_value_unchanged" "1" 0
expect_no_err "test_get_wider_continuation_line_key_prints_no_error"

R="$(repo_with ok_continuation_colon $'w:\n  a: 1\n      see: this\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_wider_continuation_line_with_colon_returns_next_sibling" "2" 0
expect_no_err "test_get_wider_continuation_line_with_colon_prints_no_error"

# (f) Keys sharing a prefix are read exactly, in either order.
R="$(repo_with ok_prefix_ww_first $'ww:\n  b: 9\nw:\n  b: 2\n')"
run_in_err "$R" get w.b
expect "test_get_prefix_sharing_block_w_after_ww_returns_w_value" "2" 0
expect_no_err "test_get_prefix_sharing_block_w_after_ww_prints_no_error"
run_in_err "$R" get ww.b
expect "test_get_prefix_sharing_block_ww_before_w_returns_ww_value" "9" 0
expect_no_err "test_get_prefix_sharing_block_ww_before_w_prints_no_error"

R="$(repo_with ok_prefix_w_first $'w:\n  b: 2\nww:\n  b: 9\n')"
run_in_err "$R" get w.b
expect "test_get_prefix_sharing_block_w_before_ww_returns_w_value" "2" 0
expect_no_err "test_get_prefix_sharing_block_w_before_ww_prints_no_error"
run_in_err "$R" get ww.b
expect "test_get_prefix_sharing_block_ww_after_w_returns_ww_value" "9" 0
expect_no_err "test_get_prefix_sharing_block_ww_after_w_prints_no_error"

# w lacks the key but ww has it: w.b must stay absent, not borrow ww's value.
R="$(repo_with ok_prefix_absent $'w:\n  a: 1\nww:\n  b: 9\n')"
run_in_err "$R" get w.b
expect "test_get_prefix_sharing_block_absent_in_w_does_not_read_ww" "" 0
expect_no_err "test_get_prefix_sharing_block_absent_in_w_prints_no_error"

R="$(repo_with ok_prefix_scalar $'ww: y\nw: x\n')"
run_in_err "$R" get w
expect "test_get_prefix_sharing_top_level_scalars_read_exactly" "x" 0
expect_no_err "test_get_prefix_sharing_top_level_scalars_prints_no_error"

# (g) Tab-indented block, every child with the same tab prefix, plus a tab-only
# blank line and a tab-indented comment (the plain two-child case is covered above).
R="$(repo_with ok_tab_block $'w:\n\ta: 1\n\t# note\n\t\n\tb: [x, y]\n')"
run_in_err "$R" list w.b
expect "test_list_tab_indented_block_with_comment_and_blank_returns_items" "$(printf 'x\ny')" 0
expect_no_err "test_list_tab_indented_block_with_comment_and_blank_prints_no_error"
run_in_err "$R" get w.a
expect "test_get_tab_indented_block_first_child_returns_value" "1" 0
expect_no_err "test_get_tab_indented_block_first_child_prints_no_error"

# git failure: say what git needs instead of a bare "not in a git repo", and keep
# git's own message (LC_ALL=C: git translates its "fatal:" prefix). Asserting
# "fatal:" fails if git's stderr is ever discarded again.
LC_ALL=C run_in_err "$NOTREPO" get k
expect "test_get_outside_git_repo_with_key_exits_2" "" 2
expect_err "test_get_outside_git_repo_message_names_git_requirement" "needs git >= 2.31"
expect_err "test_get_outside_git_repo_keeps_gits_own_fatal_message" "fatal:"

R="$(repo_with gitok $'k: v\n')"
run_in_err "$R" get k
expect "test_get_inside_git_repo_returns_value" "v" 0
expect_no_err "test_get_inside_git_repo_prints_no_error"

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
