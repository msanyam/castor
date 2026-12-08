#!/usr/bin/env bash
# Tests for shared/ledger-append:
#   ledger-append [-C <dir>] <event> [--arg <key> <value>]... [--argjson <key> <json>]...
# It reads `castor-config get ledger`, resolves a relative path against the main
# checkout (parent of the absolute git common dir), skips with exit 0 when there is
# no ledger key or HEAD is detached, and appends one JSON line with ts, branch and
# event added. Exit 1 on a jq or write failure, 2 on usage. Every case runs in temp
# git repos (bare origin, clone, linked worktree); no network, nothing mocked.
# Writes take the lock directory <ledger>.lock, so concurrent worktrees never splice
# lines; a lock held for ~5 s makes the script exit 1 ("could not lock"). Success,
# skip and detached-HEAD outcomes are all visible (stdout "wrote", stdout "skipped
# (no ledger configured)", stderr "skipped: detached HEAD ... NOT recorded"). Every
# no-write assertion is paired with a positive twin on the same setup, so a script
# that exits 0 and writes nothing fails a test.
# Every written line is checked with fixtures/contract/ledger-validator.jq, the same
# program test-contract.sh uses.
# LEDGER_APPEND overrides the script path, so a reconcile step can point it at a
# deliberately broken copy to prove the tests can fail. LEDGER_VALIDATOR overrides
# the jq program, as in test-contract.sh.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
LEDGER_APPEND="${LEDGER_APPEND:-$REPO_ROOT/shared/ledger-append}"
VALIDATOR_FILE="$SCRIPT_DIR/fixtures/contract/ledger-validator.jq"
LEDGER_VALIDATOR="${LEDGER_VALIDATOR:-$(cat "$VALIDATOR_FILE" 2>/dev/null)}"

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
# it on branch main. Prints the clone path.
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

# write_manifest <repo> [ledger]: untracked manifest in the main checkout; with no
# second argument the manifest has no ledger key.
write_manifest() {
  mkdir -p "$1/.claude"
  if [ "$#" -ge 2 ]; then
    printf 'version: 1\nledger: %s\n' "$2" > "$1/.claude/castor.yaml"
  else
    printf 'version: 1\n' > "$1/.claude/castor.yaml"
  fi
}

# add_worktree <repo> <path> <branch>: linked worktree on a new branch.
add_worktree() {
  git -C "$1" worktree add -q "$2" -b "$3" 2>/dev/null
}

# run_in <dir> <args...>: runs the script with that cwd. Sets OUT, ERR and RC.
run_in() {
  local dir="$1" errfile="$TEST_ROOT/stderr.txt"
  shift
  RC=0
  OUT="$(cd "$dir" && "$LEDGER_APPEND" "$@" 2>"$errfile")" || RC=$?
  ERR="$(cat "$errfile")"
}

# --- assertions: each records a reason on failure; finish prints one verdict --
REASONS=""
begin() { REASONS=""; }
check() { # <description> <command...>: passes when the command succeeds
  local desc="$1"
  shift
  "$@" >/dev/null 2>&1 || REASONS="$REASONS; $desc"
}
finish() { # <test name>
  if [ -z "$REASONS" ]; then
    pass "$1"
  else
    fail "$1 (rc=$RC out=[$OUT] err=[$ERR]$REASONS)"
  fi
}

rc_is() { [ "$RC" -eq "$1" ]; }
line_count() { [ "$(wc -l < "$1" 2>/dev/null | tr -d ' ')" = "$2" ]; } # <file> <n>
exists() { [ -e "$1" ]; }
absent() { [ ! -e "$1" ]; }
# no_jsonl_under <dir>: no *.jsonl file anywhere below dir.
no_jsonl_under() { [ -z "$(find "$1" -name '*.jsonl' 2>/dev/null)" ]; }
# line_jq <file> <n> <jq args...>: line n of file satisfies the jq -e filter.
line_jq() {
  local f="$1" n="$2"
  shift 2
  sed -n "${n}p" "$f" | jq -e "$@" >/dev/null 2>&1
}
# verdict_true <file> <n>: the shared ledger validator says true for line n.
verdict_true() {
  [ "$(sed -n "${2}p" "$1" | jq -r "$LEDGER_VALIDATOR" 2>/dev/null)" = "true" ]
}
# every_line_parses <file>: no partial line, each line is a JSON object.
every_line_parses() { jq -e 'type == "object"' "$1" >/dev/null 2>&1; }
# err_has / out_has <text>: stderr / stdout of the last run_in contains the text.
err_has() { case "$ERR" in *"$1"*) return 0 ;; esac; return 1; }
out_has() { case "$OUT" in *"$1"*) return 0 ;; esac; return 1; }
err_nonempty() { [ -n "$ERR" ]; }
within() { [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; } # within <n> <min> <max>
_not() { ! "$@"; } # _not <command...>: passes when the command fails
# err_names_key <key>: stderr names the key as a whole word on a line that is not
# the usage line (the usage text itself mentions <event> and <key>).
err_names_key() {
  printf '%s\n' "$ERR" | grep -v '^usage:' | grep -Eq "(^|[^A-Za-z_])$1([^A-Za-z_]|\$)"
}
# cause_precedes_usage <needle>: line 1 of stderr holds the cause, a later line the usage.
cause_precedes_usage() {
  printf '%s\n' "$ERR" | sed -n 1p | grep -qF -- "$1" &&
    printf '%s\n' "$ERR" | sed -n '2,$p' | grep -q '^usage:'
}
# expect_fail <label> <rc> <needle> <args...>: runs the script in $R; a wrong rc or a
# stderr without the needle is appended to BAD (the caller starts BAD empty).
expect_fail() {
  local label="$1" want="$2" needle="$3"
  shift 3
  run_in "$R" "$@"
  [ "$RC" -eq "$want" ] || BAD="$BAD; $label rc=$RC want $want"
  case "$ERR" in *"$needle"*) ;; *) BAD="$BAD; $label stderr lacks [$needle]" ;; esac
}

echo "ledger-append"

if [ ! -x "$LEDGER_APPEND" ]; then
  fail "shared/ledger-append exists and is executable"
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  exit 1
fi
pass "shared/ledger-append exists and is executable"

if [ -z "$LEDGER_VALIDATOR" ] || ! command -v jq >/dev/null 2>&1; then
  fail "jq is installed and fixtures/contract/ledger-validator.jq is not empty"
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  exit 1
fi

# --- no ledger key: nothing is written anywhere ------------------------------
begin
R="$(new_clone no_key)"
write_manifest "$R"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 0" rc_is 0
check "stdout says skipped (no ledger configured)" out_has "skipped (no ledger configured)"
check "no .castor directory in the checkout" absent "$R/.castor"
check "no jsonl file in the checkout" no_jsonl_under "$R"
check "no jsonl file next to the checkout" no_jsonl_under "$TEST_ROOT/no_key.origin.git"
# Positive twin: same repo and call once a ledger is configured does write.
write_manifest "$R" ".castor/ledger.jsonl"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: rc 0 with a ledger configured" rc_is 0
check "twin: the line is written" line_count "$R/.castor/ledger.jsonl" 1
check "twin: stdout does not say skipped" _not out_has "skipped"
finish "test_ledger_append_no_ledger_key_writes_nothing"

# --- a commit line: one line, valid, oid kept ---------------------------------
begin
R="$(new_clone commit_line)"
write_manifest "$R" ".castor/ledger.jsonl"
OID="$(git -C "$R" rev-parse HEAD)"
run_in "$R" commit --arg oid "$OID"
L="$R/.castor/ledger.jsonl"
check "rc 0" rc_is 0
check "stdout says wrote commit to" out_has "ledger-append: wrote commit to"
check "stdout names the ledger path" out_has "$L"
check "no lock directory is left behind" absent "$L.lock"
check "exactly one line" line_count "$L" 1
check "validator verdict true" verdict_true "$L" 1
check ".oid equals the input" line_jq "$L" 1 --arg o "$OID" '.oid == $o'
check ".event is commit" line_jq "$L" 1 '.event == "commit"'
check ".branch is main" line_jq "$L" 1 '.branch == "main"'
finish "test_ledger_append_commit_line_valid"

# --- from a linked worktree subdirectory: the line lands in the main checkout --
# Review Focus 1: a relative ledger path must resolve against the main checkout,
# not the worktree and not the subdirectory the caller stands in.
begin
R="$(new_clone wt_subdir)"
write_manifest "$R" ".castor/ledger.jsonl"
WT="$TEST_ROOT/wt_subdir-wt"
add_worktree "$R" "$WT" feat/x
mkdir -p "$WT/sub/deep"
OID="$(git -C "$WT" rev-parse HEAD)"
run_in "$WT/sub/deep" commit --arg oid "$OID"
L="$R/.castor/ledger.jsonl"
check "rc 0" rc_is 0
check "line is in <main>/.castor/ledger.jsonl" line_count "$L" 1
check "validator verdict true" verdict_true "$L" 1
check "branch is the worktree's branch" line_jq "$L" 1 '.branch == "feat/x"'
check "nothing under the worktree" no_jsonl_under "$WT"
check "no .castor directory in the worktree" absent "$WT/.castor"
check "no .castor directory in the subdirectory" absent "$WT/sub/deep/.castor"
finish "test_ledger_append_from_worktree_subdir_writes_main"

# --- absolute ledger path is used as is ---------------------------------------
begin
R="$(new_clone abs_path)"
ABS="$TEST_ROOT/elsewhere/out/l.jsonl"
write_manifest "$R" "$ABS"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 0" rc_is 0
check "written at the absolute path" line_count "$ABS" 1
check "validator verdict true" verdict_true "$ABS" 1
check "nothing written under the checkout" no_jsonl_under "$R"
finish "test_ledger_append_absolute_ledger_path"

# --- detached HEAD: skipped, exit 0 -------------------------------------------
begin
R="$(new_clone detached)"
write_manifest "$R" ".castor/ledger.jsonl"
git -C "$R" checkout -q --detach
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 0" rc_is 0
check "stderr says skipped: detached HEAD" err_has "skipped: detached HEAD"
check "stderr says the event was NOT recorded" err_has "NOT recorded"
check "no ledger file" absent "$R/.castor/ledger.jsonl"
check "no jsonl file in the checkout" no_jsonl_under "$R"
# Positive twin: same repo and call back on a branch does write, with no skip notice.
git -C "$R" checkout -q main
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: rc 0 on a branch" rc_is 0
check "twin: the line is written" line_count "$R/.castor/ledger.jsonl" 1
check "twin: stderr has no detached-HEAD notice" _not err_has "detached HEAD"
finish "test_ledger_append_detached_head_skips"

# --- an empty why is dropped; a non-empty one is kept -------------------------
begin
R="$(new_clone empty_why)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
run_in "$R" gate --arg gate slice1 --arg item "slice 1 shape" --arg decision accept --arg why ''
check "rc 0 for the empty why" rc_is 0
check "stdout says wrote gate to" out_has "ledger-append: wrote gate to"
check "one line" line_count "$L" 1
check "validator verdict true" verdict_true "$L" 1
check "the line has no why key" line_jq "$L" 1 'has("why") | not'
check "the other pairs are kept" line_jq "$L" 1 '.gate == "slice1" and .item == "slice 1 shape" and .decision == "accept"'
run_in "$R" gate --arg gate slice1 --arg item "slice 1 shape" --arg decision accept --arg why 'split it'
check "rc 0 for a non-empty why" rc_is 0
check "a non-empty why is kept" line_jq "$L" 2 '.why == "split it"'
finish "test_ledger_append_empty_why_omitted"

# --- --argjson arrays stay arrays ---------------------------------------------
begin
R="$(new_clone argjson)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
run_in "$R" writer_done --arg agent code-writer --arg task T1 --argjson gaps '[]' --argjson deviations '["a"]'
check "rc 0" rc_is 0
check "one line" line_count "$L" 1
check "validator verdict true" verdict_true "$L" 1
check ".deviations == [\"a\"]" line_jq "$L" 1 '.deviations == ["a"]'
check ".gaps == []" line_jq "$L" 1 '.gaps == []'
finish "test_ledger_append_argjson_arrays"

# --- a quote and a dollar sign arrive verbatim --------------------------------
begin
R="$(new_clone verbatim)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
WHY="it's "'$HOME'
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)" --arg why "$WHY"
check "rc 0" rc_is 0
check "one line" line_count "$L" 1
check "validator verdict true" verdict_true "$L" 1
check ".why is the literal text" line_jq "$L" 1 --arg w "$WHY" '.why == $w'
finish "test_ledger_append_quote_and_dollar_verbatim"

# --- a bad --argjson fails with exit 1 and leaves no partial line --------------
begin
R="$(new_clone bad_argjson)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
run_in "$R" writer_done --arg agent code-writer --arg task T1 --argjson gaps '[oops' --argjson deviations '[]'
check "rc 1" rc_is 1
check "stderr is non-empty" err_nonempty
check "still exactly the first line" line_count "$L" 1
check "the file holds only whole JSON lines" every_line_parses "$L"
finish "test_ledger_append_bad_argjson_exits_1"

# --- -C targets the other repo: its ledger key, its branch --------------------
begin
RA="$(new_clone dashc_a)"
RB="$(new_clone dashc_b)"
write_manifest "$RA" ".castor/a.jsonl"
write_manifest "$RB" ".castor/b.jsonl"
WTB="$TEST_ROOT/dashc_b-wt"
add_worktree "$RB" "$WTB" b-feat
run_in "$RA" -C "$WTB" commit --arg oid "$(git -C "$WTB" rev-parse HEAD)"
LB="$RB/.castor/b.jsonl"
check "rc 0" rc_is 0
check "the line is in B's ledger" line_count "$LB" 1
check "validator verdict true" verdict_true "$LB" 1
check "the line carries B's branch" line_jq "$LB" 1 '.branch == "b-feat"'
check "A's ledger is untouched" absent "$RA/.castor/a.jsonl"
check "A has no .castor directory" absent "$RA/.castor"
check "B's worktree holds no ledger" no_jsonl_under "$WTB"
finish "test_ledger_append_dash_c_other_repo_writes_that_repo"

# --- usage errors exit 2 and write nothing ------------------------------------
# The manifest names a ledger, so a usage check that ran after the no-ledger skip
# would not be hidden by it.
begin
R="$(new_clone usage)"
write_manifest "$R" ".castor/ledger.jsonl"
BAD=""
run_in "$R"
[ "$RC" -eq 2 ] || BAD="$BAD; no event rc=$RC"
run_in "$R" ''
[ "$RC" -eq 2 ] || BAD="$BAD; empty event rc=$RC"
run_in "$R" commit --arg oid
[ "$RC" -eq 2 ] || BAD="$BAD; --arg missing value rc=$RC"
run_in "$R" commit --arg
[ "$RC" -eq 2 ] || BAD="$BAD; --arg missing key and value rc=$RC"
run_in "$R" writer_done --argjson gaps
[ "$RC" -eq 2 ] || BAD="$BAD; --argjson missing value rc=$RC"
run_in "$R" commit --arg Bad-Key x
[ "$RC" -eq 2 ] || BAD="$BAD; key Bad-Key rc=$RC"
run_in "$R" commit --argjson Bad-Key '[]'
[ "$RC" -eq 2 ] || BAD="$BAD; argjson key Bad-Key rc=$RC"
REASONS="$BAD"
check "nothing written by any usage error" absent "$R/.castor/ledger.jsonl"
# Positive twin: same repo and manifest, a valid call after the bad ones writes.
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: a valid call exits 0" rc_is 0
check "twin: a valid call writes its line" line_count "$R/.castor/ledger.jsonl" 1
finish "test_ledger_append_usage_exits_2"

# --- every usage error says why before the usage line --------------------------
begin
R="$(new_clone usage_cause)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
BAD=""
# usage_case <label> <needle> <args...>: exit 2, cause on line 1, usage line after.
usage_case() {
  local label="$1" needle="$2"
  shift 2
  expect_fail "$label" 2 "$needle" "$@"
  cause_precedes_usage "$needle" || BAD="$BAD; $label: line 1 is not the cause [$needle] followed by usage"
}
usage_case "bad key" "must match" commit --arg Bad-Key x
usage_case "bad argjson key" "must match" commit --argjson Bad-Key '[]'
usage_case "unknown argument" "unknown argument" commit --bogus x
usage_case "--arg with only a key" "--arg needs" commit --arg oid
usage_case "--argjson with only a key" "--argjson needs" writer_done --argjson gaps
usage_case "-C with no value" "-C needs" -C
usage_case "no event" "event is required"
run_in "$R" -C ''
[ "$RC" -eq 2 ] || BAD="$BAD; -C '' rc=$RC want 2"
case "$ERR" in *usage:*) ;; *) BAD="$BAD; -C '' prints no usage line" ;; esac
REASONS="$BAD"
check "nothing written by any usage error" absent "$L"
# Positive twin: same repo and manifest, a valid call writes and prints no usage.
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: a valid call exits 0" rc_is 0
check "twin: a valid call writes its line" line_count "$L" 1
check "twin: a valid call prints no usage" _not err_has "usage:"
finish "test_ledger_append_usage_cause_precedes_usage"

# --- keys are checked locale-proof: uppercase never passes [a-z] ---------------
# On bash 3.2 under en_US.UTF-8 a bracket range [a-z] matched uppercase letters.
for LOC in en_US.UTF-8 C; do
  begin
  R="$(new_clone "locale_${LOC%%.*}")"
  write_manifest "$R" ".castor/ledger.jsonl"
  L="$R/.castor/ledger.jsonl"
  LC_ALL="$LOC" run_in "$R" commit --arg BadKey x --arg oid "$(git -C "$R" rev-parse HEAD)"
  check "rc 2 for BadKey under LC_ALL=$LOC" rc_is 2
  check "stderr is non-empty" err_nonempty
  check "nothing written for BadKey" absent "$L"
  LC_ALL="$LOC" run_in "$R" commit --arg Bad-Key x
  check "rc 2 for Bad-Key under LC_ALL=$LOC" rc_is 2
  check "nothing written for Bad-Key" absent "$L"
  # Positive twin: same locale, same repo, an all-lowercase key (with underscore) writes.
  LC_ALL="$LOC" run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)" --arg good_key x
  check "twin: rc 0 for good_key under LC_ALL=$LOC" rc_is 0
  check "twin: the line is written" line_count "$L" 1
  check "twin: good_key is kept" line_jq "$L" 1 '.good_key == "x"'
  finish "test_ledger_append_uppercase_key_exits_2_under_LC_ALL_${LOC%%.*}"
done

# --- reserved and duplicate keys exit 2 and name the key -----------------------
begin
R="$(new_clone reserved)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
BAD=""
# keyed_case <label> <key> <needle> <args...>: exit 2, needle in stderr, key named.
keyed_case() {
  local label="$1" key="$2" needle="$3"
  shift 3
  expect_fail "$label" 2 "$needle" "$@"
  err_names_key "$key" || BAD="$BAD; $label: stderr does not name key [$key]"
}
keyed_case "reserved ts" ts reserved commit --arg ts X
keyed_case "reserved branch" branch reserved commit --arg branch X
keyed_case "reserved event" event reserved commit --arg event X
keyed_case "duplicate why" why twice commit --arg why a --arg why b
keyed_case "duplicate across --arg and --argjson" n twice commit --argjson n 1 --arg n x
REASONS="$BAD"
check "nothing written by any reserved or duplicate key" absent "$L"
# Positive twin: same repo, a valid call carrying a why and a number writes both.
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)" --arg why a --argjson n 1
check "twin: a valid call exits 0" rc_is 0
check "twin: a valid call writes its line" line_count "$L" 1
check "twin: why and n are kept" line_jq "$L" 1 '.why == "a" and .n == 1'
finish "test_ledger_append_reserved_or_duplicate_key_exits_2"

# --- bad -C directory: exit 1 with a reason -----------------------------------
begin
R="$(new_clone bad_dashc)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
run_in "$R" -C "$TEST_ROOT/no-such-dir" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 1" rc_is 1
check "stderr is non-empty" err_nonempty
check "nothing written" absent "$L"
# Positive twin: same repo and call with a real -C dir writes.
run_in "$TEST_ROOT" -C "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: rc 0 with a real -C dir" rc_is 0
check "twin: the line is written" line_count "$L" 1
finish "test_ledger_append_bad_dash_c_dir_exits_1"

# --- an uncreatable ledger location: exit 1 with a reason ----------------------
begin
R="$(new_clone bad_ledger_path)"
write_manifest "$R" "/dev/null/x"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 1" rc_is 1
check "stderr is non-empty" err_nonempty
check "nothing written under the checkout" no_jsonl_under "$R"
check "no .castor directory in the checkout" absent "$R/.castor"
# Positive twin: same repo and call with a creatable ledger path writes.
write_manifest "$R" ".castor/ledger.jsonl"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: rc 0 with a creatable path" rc_is 0
check "twin: the line is written" line_count "$R/.castor/ledger.jsonl" 1
finish "test_ledger_append_uncreatable_ledger_path_exits_1"

# --- castor-config failure: exit 1 with a reason ------------------------------
# A block-valued ledger key (ledger: then an indented line) makes castor-config exit 2.
begin
R="$(new_clone config_fail)"
mkdir -p "$R/.claude"
printf 'version: 1\nledger:\n  path: .castor/ledger.jsonl\n' > "$R/.claude/castor.yaml"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 1" rc_is 1
check "stderr is non-empty" err_nonempty
check "no .castor directory in the checkout" absent "$R/.castor"
check "no jsonl file in the checkout" no_jsonl_under "$R"
# Positive twin: same repo with a scalar ledger value writes.
write_manifest "$R" ".castor/ledger.jsonl"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "twin: rc 0 with a scalar ledger" rc_is 0
check "twin: the line is written" line_count "$R/.castor/ledger.jsonl" 1
finish "test_ledger_append_castor_config_failure_exits_1"

# --- the lock: a stale lock blocks the write after ~5 s; no lock, it writes -----
# The only slow test: the script waits ~5 s for a lock that never clears.
begin
R="$(new_clone lock_timeout)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
mkdir -p "$R/.castor"
mkdir "$L.lock"
T0="$(date +%s)"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
ELAPSED=$(($(date +%s) - T0))
check "rc 1 with the lock held" rc_is 1
check "stderr says could not lock" err_has "could not lock"
check "the line is NOT appended" absent "$L"
check "it waited about 5 s (accepted 3..20 s, measured ${ELAPSED}s)" within "$ELAPSED" 3 20
finish "test_ledger_append_held_lock_times_out_exits_1"

# Positive twin: same repo, same pre-created directory, no stale lock.
begin
R="$(new_clone lock_free)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
mkdir -p "$R/.castor"
run_in "$R" commit --arg oid "$(git -C "$R" rev-parse HEAD)"
check "rc 0 with no lock held" rc_is 0
check "the line is appended" line_count "$L" 1
check "validator verdict true" verdict_true "$L" 1
check "the lock directory is gone after the run" absent "$L.lock"
finish "test_ledger_append_free_lock_writes_and_releases"

# --- concurrent writers: 12 x 8 appends of ~5 KB never corrupt or mix a line ----
# A bash printf >> of a line over ~1 KB is several write() calls, so unlocked
# writers splice lines together. Each writer's why is one repeated letter.
begin
R="$(new_clone concurrent)"
write_manifest "$R" ".castor/ledger.jsonl"
L="$R/.castor/ledger.jsonl"
FAILED="$TEST_ROOT/concurrent.failed"
: > "$FAILED"
for LETTER in a b c d e f g h i j k l; do
  PAYLOAD="$(head -c 5000 /dev/zero | tr '\0' "$LETTER")"
  (
    cd "$R" || exit 1
    n=0
    while [ "$n" -lt 8 ]; do
      "$LEDGER_APPEND" gate --arg gate slice1 --arg item "writer $LETTER" --arg decision accept \
        --arg why "$PAYLOAD" >/dev/null 2>>"$FAILED.err" || echo "$LETTER" >> "$FAILED"
      n=$((n + 1))
    done
  ) &
done
wait
RC=0
OUT=""
ERR="failed writers: $(tr '\n' ' ' < "$FAILED"); stderr: $(head -c 300 "$FAILED.err" 2>/dev/null)"
check "every append exited 0" [ ! -s "$FAILED" ]
check "exactly 96 lines" line_count "$L" 96
check "jq -c . parses the file and yields 96 values" [ "$(jq -c . "$L" 2>/dev/null | wc -l | tr -d ' ')" = 96 ]
check "every line is a valid ledger line" [ "$(jq -r "$LEDGER_VALIDATOR" "$L" 2>/dev/null | sort -u)" = "true" ]
check "every why is one writer's uniform 5000-char payload" \
  jq -e -s 'all(.[]; (.why | length) == 5000 and (.why | explode | unique | length) == 1)' "$L"
check "12 distinct writers, 8 lines each" \
  jq -e -s 'group_by(.why) | length == 12 and (map(length == 8) | all)' "$L"
check "the lock directory is gone" absent "$L.lock"
finish "test_ledger_append_concurrent_writers_never_corrupt_lines"

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
