#!/usr/bin/env bash
# Tests for shared/history-dirs: "record" reads SessionStart JSON on stdin and
# appends the conversation's project folder to a registry in the git common dir;
# "list" prints the real path of every project folder that belongs to the repo,
# by name or by registry. Also checks the hooks.json and sources.md wiring.
# Every case runs in temp repos; no network, nothing mocked, ~/.claude untouched.
# HISTORY_DIRS overrides the script path, so a reconcile step can point it at a
# deliberately broken copy to prove the tests can fail.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HISTORY_DIRS="${HISTORY_DIRS:-$REPO_ROOT/shared/history-dirs}"
# Every case runs the script from another directory.
case "$HISTORY_DIRS" in /*) ;; *) HISTORY_DIRS="$PWD/$HISTORY_DIRS" ;; esac
HOOKS_JSON="$REPO_ROOT/hooks/hooks.json"
SOURCES_MD="$REPO_ROOT/skills/improve-agents/references/sources.md"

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
# The chmod restores write permission if a case was interrupted.
trap 'chmod -R u+w "$TEST_ROOT" 2>/dev/null; rm -rf "$TEST_ROOT"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export HOME="$TEST_ROOT/home"
export LC_ALL=C
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR CLAUDE_CONFIG_DIR
NEUTRAL="$TEST_ROOT/neutral" # not a git repo
mkdir -p "$HOME" "$NEUTRAL"

# new_repo <name>: repo with one commit. Prints its path.
new_repo() {
  local repo="$TEST_ROOT/$1/repo"
  git init -q "$repo"
  git -C "$repo" config user.email "test@example.invalid"
  git -C "$repo" config user.name "test"
  git -C "$repo" config commit.gpgsign false
  git -C "$repo" commit -q --allow-empty -m seed
  printf '%s\n' "$repo"
}

registry_of() { printf '%s\n' "$1/.git/castor/history-dirs"; }

# hook_json <cwd> <transcript_path>: what Claude Code sends on SessionStart.
hook_json() {
  jq -cn --arg cwd "$1" --arg t "$2" '{cwd: $cwd, transcript_path: $t, source: "startup"}'
}

# collect <rc>: sets RC, OUT and ERR from the last run's capture files.
collect() {
  RC="$1"
  OUT="$(cat "$TEST_ROOT/stdout.txt")"
  ERR="$(cat "$TEST_ROOT/stderr.txt")"
}

# record_in <dir> <stdin>: run "record" from <dir>.
record_in() {
  local rc=0
  (cd "$1" && printf '%s' "$2" | "$HISTORY_DIRS" record) \
    >"$TEST_ROOT/stdout.txt" 2>"$TEST_ROOT/stderr.txt" || rc=$?
  collect "$rc"
}

# run_in <dir> [args...]: run the script from <dir> with empty stdin.
run_in() {
  local dir="$1" rc=0
  shift
  (cd "$dir" && "$HISTORY_DIRS" "$@" </dev/null) \
    >"$TEST_ROOT/stdout.txt" 2>"$TEST_ROOT/stderr.txt" || rc=$?
  collect "$rc"
}

# quiet: exit 0 with not one byte on stdout or stderr.
quiet() {
  [ "$RC" -eq 0 ] && [ ! -s "$TEST_ROOT/stdout.txt" ] && [ ! -s "$TEST_ROOT/stderr.txt" ]
}

detail() { echo "rc=$RC; out=[$OUT]; err=[$ERR]"; }

content_of() { if [ -f "$1" ]; then cat "$1"; else echo "<no file>"; fi; }

# expect_recorded <label> <registry> <expected-content>
expect_recorded() {
  local got
  got="$(content_of "$2")"
  if quiet && [ "$got" = "$3" ]; then
    pass "$1"
  else
    fail "$1 ($(detail); registry=[$got], want [$3])"
  fi
}

# expect_nothing <label> <registry>
expect_nothing() {
  if quiet && [ ! -e "$2" ]; then
    pass "$1"
  else
    fail "$1 ($(detail); registry=[$(content_of "$2")], want none)"
  fi
}

# expect_list <label> [expected lines...]: in sorted order, exit 0.
expect_list() {
  local label="$1" want=""
  shift
  [ "$#" -gt 0 ] && want="$(printf '%s\n' "$@")"
  if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ] && [ -z "$ERR" ]; then
    pass "$label"
  else
    fail "$label ($(detail); want out=[$want])"
  fi
}

finish() {
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  [ "$FAILURES" -eq 0 ]
  exit
}

echo "history-dirs"

if [ ! -x "$HISTORY_DIRS" ]; then
  fail "shared/history-dirs exists and is executable"
  finish
fi
pass "shared/history-dirs exists and is executable"

ENC="-tmp-work-repo"

# --- record ------------------------------------------------------------------

R="$(new_repo main)"
REG="$(registry_of "$R")"
FOLDER="$TEST_ROOT/main/projects/$ENC"
mkdir -p "$FOLDER"
record_in "$NEUTRAL" "$(hook_json "$R" "$FOLDER/a.jsonl")"
expect_recorded "test_record_main_checkout_appends_folder" "$REG" "$FOLDER"
record_in "$NEUTRAL" "$(hook_json "$R" "$FOLDER/b.jsonl")"
expect_recorded "test_record_same_folder_again_keeps_one_line" "$REG" "$FOLDER"

R="$(new_repo linked)"
REG="$(registry_of "$R")"
FOLDER="$TEST_ROOT/linked/projects/-linked-wt"
git -C "$R" worktree add -q "$TEST_ROOT/linked/wt" -b linked-branch >/dev/null 2>&1
record_in "$NEUTRAL" "$(hook_json "$TEST_ROOT/linked/wt" "$FOLDER/a.jsonl")"
expect_recorded "test_record_linked_worktree_writes_main_common_dir" "$REG" "$FOLDER"

R="$(new_repo subdir)"
REG="$(registry_of "$R")"
mkdir -p "$R/sub/deeper"
record_in "$NEUTRAL" "$(hook_json "$R/sub/deeper" "$TEST_ROOT/subdir/projects/x/a.jsonl")"
expect_recorded "test_record_cwd_in_subdirectory_writes_common_dir" "$REG" "$TEST_ROOT/subdir/projects/x"

R="$(new_repo absent)"
FOLDER="$TEST_ROOT/absent/projects/-not-created-yet"
record_in "$NEUTRAL" "$(hook_json "$R" "$FOLDER/a.jsonl")"
expect_recorded "test_record_missing_folder_is_recorded_anyway" "$(registry_of "$R")" "$FOLDER"

R="$(new_repo spaces)"
FOLDER="$TEST_ROOT/spaces/my  projects/-a folder"
record_in "$NEUTRAL" "$(hook_json "$R" "$FOLDER/a.jsonl")"
expect_recorded "test_record_path_with_spaces_is_verbatim" "$(registry_of "$R")" "$FOLDER"

# Each folder is a substring or a regex match of an earlier line, so only an
# exact, literal whole-line comparison appends all four.
R="$(new_repo exact)"
P="$TEST_ROOT/exact/projects"
for name in abc-def abc axb a.b; do
  record_in "$NEUTRAL" "$(hook_json "$R" "$P/$name/s.jsonl")"
done
expect_recorded "test_record_compares_whole_lines_literally" "$(registry_of "$R")" \
  "$(printf '%s\n' "$P/abc-def" "$P/abc" "$P/axb" "$P/a.b")"

# Nothing-written cases run from inside a repo, so a script that falls back to
# its own working directory is caught.
R="$(new_repo bad)"
REG="$(registry_of "$R")"
T="$TEST_ROOT/bad/projects/x/a.jsonl"
mkdir -p "$TEST_ROOT/bad/nongit"

record_in "$R" "$(hook_json "$TEST_ROOT/bad/nongit" "$T")"
expect_nothing "test_record_cwd_not_a_repo_writes_nothing" "$REG"
if [ -z "$(find "$TEST_ROOT/bad/nongit" -mindepth 1)" ]; then
  pass "test_record_cwd_not_a_repo_leaves_it_empty"
else
  fail "test_record_cwd_not_a_repo_leaves_it_empty"
fi
record_in "$R" "$(hook_json "$TEST_ROOT/bad/gone" "$T")"
expect_nothing "test_record_cwd_missing_writes_nothing" "$REG"
record_in "$R" ""
expect_nothing "test_record_empty_stdin_writes_nothing" "$REG"
record_in "$R" '{"cwd": '
expect_nothing "test_record_bad_json_writes_nothing" "$REG"
record_in "$R" "$(jq -cn --arg cwd "$R" '{cwd: $cwd, source: "startup"}')"
expect_nothing "test_record_no_transcript_path_writes_nothing" "$REG"
record_in "$R" "$(jq -cn --arg t "$T" '{transcript_path: $t, source: "startup"}')"
expect_nothing "test_record_no_cwd_writes_nothing" "$REG"
record_in "$R" "$(hook_json "$R" "relative/projects/x/a.jsonl")"
expect_nothing "test_record_relative_transcript_path_writes_nothing" "$REG"

# record_with_path <PATH value>: valid input, scrubbed environment. $BASH is
# absolute because PATH may be empty.
record_with_path() {
  local rc=0
  (cd "$R" && hook_json_text="$(hook_json "$R" "$T")" \
    && printf '%s' "$hook_json_text" | env -i PATH="$1" "$BASH" "$HISTORY_DIRS" record) \
    >"$TEST_ROOT/stdout.txt" 2>"$TEST_ROOT/stderr.txt" || rc=$?
  collect "$rc"
}

record_with_path ""
expect_nothing "test_record_empty_path_is_silent" "$REG"
for tool in git jq; do
  mkdir -p "$TEST_ROOT/bad/only-$tool"
  ln -s "$(command -v "$tool")" "$TEST_ROOT/bad/only-$tool/$tool"
done
record_with_path "$TEST_ROOT/bad/only-jq"
expect_nothing "test_record_git_not_on_path_is_silent" "$REG"
record_with_path "$TEST_ROOT/bad/only-git"
expect_nothing "test_record_jq_not_on_path_is_silent" "$REG"

# expect_cannot_write <label> <registry> <expected-content>
expect_cannot_write() {
  local got lines
  got="$(content_of "$2")"
  lines="$(wc -l <"$TEST_ROOT/stderr.txt" | tr -d ' ')"
  if [ "$RC" -eq 0 ] && [ ! -s "$TEST_ROOT/stdout.txt" ] && [ "$lines" = "1" ] \
    && [ "${ERR#*history-dirs: cannot write}" != "$ERR" ] \
    && [ "${ERR#*"$2"}" != "$ERR" ] && [ "$got" = "$3" ]; then
    pass "$1"
  else
    fail "$1 ($(detail); stderr lines=$lines; registry=[$got], want [$3])"
  fi
}

# A regular file where the registry's directory belongs blocks even root.
R="$(new_repo blocked)"
printf 'x\n' >"$R/.git/castor"
record_in "$NEUTRAL" "$(hook_json "$R" "$TEST_ROOT/blocked/projects/x/a.jsonl")"
expect_cannot_write "test_record_registry_dir_is_a_file_warns_once" "$(registry_of "$R")" "<no file>"

if [ "$(id -u)" -eq 0 ]; then
  echo "  [SKIP] unwritable registry cases (running as root)"
else
  R="$(new_repo readonly_file)"
  REG="$(registry_of "$R")"
  mkdir -p "$R/.git/castor"
  printf '%s\n' "/old/folder" >"$REG"
  chmod 444 "$REG"
  record_in "$NEUTRAL" "$(hook_json "$R" "$TEST_ROOT/readonly_file/projects/x/a.jsonl")"
  expect_cannot_write "test_record_readonly_registry_warns_once" "$REG" "/old/folder"
  chmod 644 "$REG"

  R="$(new_repo readonly_dir)"
  mkdir -p "$R/.git/castor"
  chmod 555 "$R/.git/castor"
  record_in "$NEUTRAL" "$(hook_json "$R" "$TEST_ROOT/readonly_dir/projects/x/a.jsonl")"
  expect_cannot_write "test_record_readonly_registry_dir_warns_once" "$(registry_of "$R")" "<no file>"
  chmod 755 "$R/.git/castor"
fi

# GIT_DIR overrides "git -C", so an inherited one must not pick the repo.
RA="$(new_repo gitdir_a)"
RB="$(new_repo gitdir_b)"
FOLDER="$TEST_ROOT/gitdir_b/projects/x"
export GIT_DIR="$RA/.git"
record_in "$NEUTRAL" "$(hook_json "$RB" "$FOLDER/a.jsonl")"
unset GIT_DIR
expect_recorded "test_record_inherited_git_dir_writes_cwd_repo" "$(registry_of "$RB")" "$FOLDER"
if [ ! -e "$(registry_of "$RA")" ]; then
  pass "test_record_inherited_git_dir_leaves_other_repo_alone"
else
  fail "test_record_inherited_git_dir_leaves_other_repo_alone"
fi

# Closed stdin once hung the script. macOS has no "timeout", so poll a
# background job; job control gives it a process group, so its children die too.
R="$(new_repo closed)"
set -m
(cd "$R" && exec "$HISTORY_DIRS" record <&-) \
  >"$TEST_ROOT/stdout.txt" 2>"$TEST_ROOT/stderr.txt" &
JOB=$!
set +m
TRIES=0
while kill -0 "$JOB" 2>/dev/null && [ "$TRIES" -lt 10 ]; do
  sleep 1
  TRIES=$((TRIES + 1))
done
if kill -0 "$JOB" 2>/dev/null; then
  kill -9 -- "-$JOB" 2>/dev/null
  wait "$JOB" 2>/dev/null
  fail "test_record_closed_stdin_returns (still running after ${TRIES}s)"
else
  RC=0
  wait "$JOB" || RC=$?
  collect "$RC"
  if [ "$RC" -eq 0 ] && [ ! -s "$TEST_ROOT/stdout.txt" ]; then
    pass "test_record_closed_stdin_returns"
  else
    fail "test_record_closed_stdin_returns ($(detail))"
  fi
fi

# --- list --------------------------------------------------------------------

# new_list_case <name>: sets R (repo), P (projects dir) and REG (registry).
new_list_case() {
  R="$(new_repo "$1")"
  P="$TEST_ROOT/$1/profile/projects"
  REG="$(registry_of "$R")"
  mkdir -p "$P" "$R/.git/castor"
}

# No registry: name matches only. A directory link counts; a sibling repo, a
# nested folder, a plain file and an unrelated folder do not.
new_list_case names
rmdir "$R/.git/castor"
OUTSIDE="$TEST_ROOT/names/a-outside"
mkdir -p "$P/$ENC--worktrees-b" "$P/$ENC" "$P/$ENC--worktrees-a" "$OUTSIDE" \
  "$P/$ENC-sibling" "$P/nested/$ENC" "$P/unrelated"
ln -s "$OUTSIDE" "$P/$ENC--worktrees-link"
printf 'x\n' >"$P/$ENC--worktrees-file"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_no_registry_prints_sorted_real_name_matches" \
  "$OUTSIDE" "$P/$ENC" "$P/$ENC--worktrees-a" "$P/$ENC--worktrees-b"

# The headline case: a worktree outside .worktrees/, recorded, then removed.
new_list_case removed
WT="$TEST_ROOT/removed/elsewhere/wt"
FOLDER="$P/-tmp-elsewhere-wt"
git -C "$R" worktree add -q "$WT" -b gone-branch >/dev/null 2>&1
record_in "$WT" "$(hook_json "$WT" "$FOLDER/a.jsonl")"
mkdir -p "$FOLDER" "$P/$ENC"
printf 'dirty\n' >"$WT/untracked.txt"
git -C "$R" worktree remove --force "$WT"
run_in "$R" list "$P" "$ENC"
if [ -e "$WT" ]; then
  fail "test_list_removed_worktree_folder_still_listed (worktree was not removed)"
else
  expect_list "test_list_removed_worktree_folder_still_listed" "$FOLDER" "$P/$ENC"
fi

new_list_case from_wt
mkdir -p "$P/-recorded" "$P/$ENC"
printf '%s\n' "$P/-recorded" >"$REG"
git -C "$R" worktree add -q "$TEST_ROOT/from_wt/wt" -b other-branch >/dev/null 2>&1
run_in "$TEST_ROOT/from_wt/wt" list "$P" "$ENC"
expect_list "test_list_from_linked_worktree_reads_main_registry" "$P/-recorded" "$P/$ENC"

new_list_case dedupe
mkdir -p "$P/$ENC"
ln -s "$P/$ENC" "$P/$ENC--worktrees-a"
ln -s "$P/$ENC" "$P/$ENC--worktrees-b"
ln -s "$P/$ENC" "$P/-recorded-alias"
printf '%s\n' "$P/$ENC" "$P/$ENC--worktrees-a" "$P/-recorded-alias" >"$REG"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_many_names_for_one_folder_prints_it_once" "$P/$ENC"

# On a case-insensitive filesystem a line in another casing names the same folder.
new_list_case casing
mkdir -p "$P/-Recorded"
if [ -d "$P/-rECORDED" ]; then
  printf '%s\n' "$P/-rECORDED" "$P/-recorded" >"$REG"
  run_in "$R" list "$P" "$ENC"
  expect_list "test_list_other_casing_prints_folder_once_with_true_casing" "$P/-Recorded"
else
  echo "  [SKIP] other-casing case (case-sensitive filesystem)"
fi

new_list_case later
printf '%s\n' "$P/-later" >"$REG"
mkdir -p "$P/$ENC"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_registry_folder_missing_is_skipped" "$P/$ENC"
mkdir -p "$P/-later"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_registry_folder_listed_once_it_exists" "$P/-later" "$P/$ENC"

new_list_case profiles
OTHER="$TEST_ROOT/profiles/other-profile/projects"
mkdir -p "$OTHER/-theirs" "$OTHER/$ENC" "$P/-ours" "$P/deep/-nested"
printf '%s\n' "$OTHER/-theirs" "$OTHER/$ENC" "$P/-ours" "$P/deep/-nested" >"$REG"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_registry_keeps_only_direct_children_of_projects_dir" "$P/-ours"

# The two parents are compared by real path, in both directions.
new_list_case parents
mkdir -p "$P/-recorded" "$P/$ENC"
ln -s "$P" "$TEST_ROOT/parents/projects-link"
printf '%s\n' "$P/-recorded" >"$REG"
run_in "$R" list "$TEST_ROOT/parents/projects-link" "$ENC"
expect_list "test_list_projects_dir_via_link_prints_real_paths" "$P/-recorded" "$P/$ENC"
printf '%s\n' "$TEST_ROOT/parents/projects-link/-recorded" >"$REG"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_registry_line_via_link_matches_real_parent" "$P/-recorded" "$P/$ENC"

new_list_case spaced
P="$TEST_ROOT/spaced/my  profile/projects"
mkdir -p "$P/-a folder" "$P/$ENC"
printf '%s\n' "$P/-a folder" >"$REG"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_paths_with_spaces" "$P/-a folder" "$P/$ENC"

new_list_case empty
mkdir -p "$P/unrelated"
run_in "$R" list "$P" "$ENC"
expect_list "test_list_nothing_found_prints_nothing"
printf '%s\n' "$TEST_ROOT/empty/no-such/projects/-x" >"$REG"
run_in "$R" list "$TEST_ROOT/empty/no-such/projects" "$ENC"
expect_list "test_list_missing_projects_dir_prints_nothing"

mkdir -p "$NEUTRAL/projects/$ENC"
run_in "$NEUTRAL" list "$NEUTRAL/projects" "$ENC"
if [ "$RC" -eq 1 ] && [ -z "$OUT" ] && [ -n "$ERR" ]; then
  pass "test_list_outside_a_repo_exits_1_with_message"
else
  fail "test_list_outside_a_repo_exits_1_with_message ($(detail))"
fi

# expect_usage <label> [args...]
R="$(new_repo usage)"
expect_usage() {
  local label="$1"
  shift
  run_in "$R" "$@"
  if [ "$RC" -eq 2 ] && [ -z "$OUT" ] && printf '%s\n' "$ERR" | grep -qi 'usage'; then
    pass "$label"
  else
    fail "$label ($(detail); want rc=2 and usage on stderr)"
  fi
}
expect_usage "test_usage_no_command"
expect_usage "test_usage_unknown_command" bogus
expect_usage "test_usage_list_no_arguments" list
expect_usage "test_usage_list_one_argument" list "$TEST_ROOT/usage"
expect_usage "test_usage_list_extra_argument" list "$TEST_ROOT/usage" "$ENC" extra

# --- wiring ------------------------------------------------------------------

# expect_hooks <label> <jq filter that must be true>
expect_hooks() {
  if jq -e "$2" "$HOOKS_JSON" >/dev/null 2>&1; then pass "$1"; else fail "$1"; fi
}

# shellcheck disable=SC2016  # ${CLAUDE_PLUGIN_ROOT} is literal text in the JSON.
expect_hooks "test_hooks_original_entry_unchanged" '.hooks.SessionStart[0] == {
  matcher: "startup|clear|compact",
  hooks: [{type: "command",
    command: "\"${CLAUDE_PLUGIN_ROOT}/hooks/run-hook.cmd\" session-start",
    shell: "bash", async: false}]}'
# shellcheck disable=SC2016
expect_hooks "test_hooks_second_entry_records_on_startup_and_resume" '
  (.hooks.SessionStart | length) == 2 and .hooks.SessionStart[1] == {
  matcher: "startup|resume",
  hooks: [{type: "command",
    command: "\"${CLAUDE_PLUGIN_ROOT}/shared/history-dirs\" record",
    shell: "bash", async: false}]}'

# Run the configured command string itself, from a plugin root with a space in
# it, so broken quoting fails. The root links to the script under test.
R="$(new_repo hook)"
FOLDER="$TEST_ROOT/hook/projects/-hooked"
PLUGIN="$TEST_ROOT/hook/plugin root"
mkdir -p "$PLUGIN/shared"
ln -s "$HISTORY_DIRS" "$PLUGIN/shared/history-dirs"
jq -r '.hooks.SessionStart[] | select(.matcher == "startup|resume") | .hooks[0].command' \
  "$HOOKS_JSON" >"$TEST_ROOT/hook/command.sh"
RC=0
hook_json "$R" "$FOLDER/a.jsonl" \
  | (cd "$NEUTRAL" && CLAUDE_PLUGIN_ROOT="$PLUGIN" bash "$TEST_ROOT/hook/command.sh") \
    >"$TEST_ROOT/stdout.txt" 2>"$TEST_ROOT/stderr.txt" || RC=$?
collect "$RC"
expect_recorded "test_hooks_command_string_records_folder" "$(registry_of "$R")" "$FOLDER"

# Both DIRS lines call "list", each with a failure branch that exits 1.
# shellcheck disable=SC2016  # literal text to find in the markdown.
CALL='DIRS=$("${CLAUDE_PLUGIN_ROOT}/shared/history-dirs" list "$CFG/projects" "$ENC")'
CALLS="$(grep -cF -- "$CALL" "$SOURCES_MD")"
if [ "$CALLS" -eq 2 ]; then
  pass "test_sources_has_exactly_two_list_calls"
else
  fail "test_sources_has_exactly_two_list_calls (found $CALLS)"
fi

# A call passes when "||" and then "exit 1" appear on its line or the next three.
GUARDED="$(CALL="$CALL" awk '
  index($0, ENVIRON["CALL"]) { left = 4; or = 0 }
  left > 0 {
    if (index($0, "||") || $0 ~ /^[ \t]*if /) or = 1
    if (or && index($0, "exit 1")) { n++; left = 0 } else left--
  }
  END { print n + 0 }
' "$SOURCES_MD")"
if [ "$GUARDED" -eq 2 ]; then
  pass "test_sources_each_list_call_exits_1_on_failure"
else
  fail "test_sources_each_list_call_exits_1_on_failure ($GUARDED of 2)"
fi

# shellcheck disable=SC2016
if grep -qF -- 'find -L "$CFG/projects"' "$SOURCES_MD"; then
  fail "test_sources_no_find_over_projects_dir"
else
  pass "test_sources_no_find_over_projects_dir"
fi

finish
