#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# SCRIPT_UNDER_TEST lets the reconcile step point this at another file to
# prove the tests can fail.
SCRIPT_UNDER_TEST="${SCRIPT_UNDER_TEST:-$REPO_ROOT/scripts/evals/run-baseline}"

# The sourceable-script contract: the last line keeps `main` from running when
# the file is sourced.
SOURCE_GUARD='[[ "${BASH_SOURCE[0]}" != "$0" ]] || main "$@"'

# Shared eval-run root that sourcing the script must never create.
EVAL_RUNS_DIR="/Users/Shared/castor-eval-runs"

FAILURES=0

die() {
    echo "error: $*" >&2
    exit 1
}

# Why two steps and a sanity check before the trap: with `cd "$(mktemp -d)"`, a
# failed mktemp makes `cd ""` keep the cwd, TEST_ROOT becomes the repo root, and
# the EXIT trap would rm -rf it.
RAW_ROOT="$(mktemp -d)" || die "mktemp -d failed"
[[ -n "$RAW_ROOT" && -d "$RAW_ROOT" ]] || die "mktemp -d returned no directory: '$RAW_ROOT'"
# Resolve with pwd -P so the root matches the literal path strings the
# function prints (macOS mktemp -d lives under a /var -> /private/var symlink).
TEST_ROOT="$(cd "$RAW_ROOT" && pwd -P)" || die "cannot resolve $RAW_ROOT"
if [[ -z "$TEST_ROOT" || "$TEST_ROOT" == "/" || "$TEST_ROOT" == "$(pwd -P)" || "$TEST_ROOT" == "$REPO_ROOT" ]]; then
    rmdir "$RAW_ROOT" 2>/dev/null || true
    die "refusing unsafe test root: '$TEST_ROOT'"
fi
OUT_DIR="$TEST_ROOT/out"
FAKE_HOME="$TEST_ROOT/home"
mkdir -p "$OUT_DIR" "$FAKE_HOME"

cleanup() {
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

# Why: every script run below is bounded so a non-terminating walk fails the
# case (alarm kills it, exit 142) instead of hanging the suite.
command -v perl >/dev/null 2>&1 || die "perl is required for the per-run timeout"
TIMEOUT_SECONDS=5

pass() {
    echo "  [PASS] $1"
}

fail() {
    echo "  [FAIL] $1"
    FAILURES=$((FAILURES + 1))
}

# Sourcing is only safe once the guard line exists: without it, sourcing
# would run main and start eval runs. Why: a real run costs budget and
# mutates /Users/Shared, so refuse to source an unguarded script.
if ! grep -Fqx -- "$SOURCE_GUARD" "$SCRIPT_UNDER_TEST" 2>/dev/null; then
    echo "run-baseline guard tests"
    fail "$SCRIPT_UNDER_TEST ends in the source guard line, so sourcing it is safe"
    echo "STATUS: FAILED ($FAILURES failure(s)); refusing to source an unguarded script"
    exit 1
fi

# run_in_sourced <name> <snippet> [args...]: sources the script in a fresh bash
# (set -e from the script cannot leak into this harness), then runs the given
# bash snippet with errexit off. Captures stdout, stderr and the exit code in
# $OUT_DIR/<name>.{out,err,rc}. HOME points at an empty dir so the host's
# files cannot leak in.
run_in_sourced() {
    local name="$1"
    local snippet="$2"
    shift 2
    local rc=0

    perl -e 'alarm shift; exec @ARGV' "$TIMEOUT_SECONDS" \
        env HOME="$FAKE_HOME" bash -c 'source "$1"; set +e; shift; eval "$1"; exit $?' \
        _ "$SCRIPT_UNDER_TEST" "$snippet" "$@" \
        >"$OUT_DIR/$name.out" 2>"$OUT_DIR/$name.err" || rc=$?
    printf '%s\n' "$rc" >"$OUT_DIR/$name.rc"
}

# run_guard <name> <dir>: runs ancestor_instruction_files <dir>.
run_guard() {
    local name="$1"
    local dir="$2"

    run_in_sourced "$name" 'ancestor_instruction_files "$2"' "$dir"
}

# new_root <case>: makes an empty per-case root under the resolved temp root.
new_root() {
    local root="$TEST_ROOT/$1"

    mkdir -p "$root"
    printf '%s\n' "$root"
}

# touch_file <path>: creates the file and its parent directories.
touch_file() {
    mkdir -p "$(dirname "$1")"
    : >"$1"
}

# lines_under <root> <name>: prints only the output lines that start with
# "<root>/". Why: the real host may have CLAUDE.md files above mktemp -d, and
# the tests must not depend on the host.
lines_under() {
    local root="$1"
    local name="$2"
    local line

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "$root"/* ]]; then
            printf '%s\n' "$line"
        fi
    done <"$OUT_DIR/$name.out"
}

assert_exit() {
    local description="$1"
    local name="$2"
    local expected="$3"
    local actual

    actual="$(cat "$OUT_DIR/$name.rc")"
    if [[ "$actual" == "$expected" ]]; then
        pass "$description"
    else
        fail "$description"
        echo "    expected exit $expected, got $actual"
        sed 's/^/      stderr: /' "$OUT_DIR/$name.err"
    fi
}

# assert_lines_under <description> <root> <name> [expected lines...]: the
# filtered output must equal the expected lines exactly, in order. No expected
# lines means the filtered output must be empty.
assert_lines_under() {
    local description="$1"
    local root="$2"
    local name="$3"
    shift 3
    local expected=""
    local actual
    local line

    for line in "$@"; do
        expected+="$line"$'\n'
    done
    actual="$(lines_under "$root" "$name")"
    if [[ -n "$actual" ]]; then
        actual+=$'\n'
    fi

    if [[ "$actual" == "$expected" ]]; then
        pass "$description"
    else
        fail "$description"
        printf '%s' "$expected" | sed 's/^/      expected: /'
        printf '%s' "$actual" | sed 's/^/      actual:   /'
    fi
}

test_ancestor_instruction_files_empty_tree_prints_nothing() {
    local root
    root="$(new_root empty)"

    run_guard empty "$root/a/b"
    assert_exit "empty tree exits 0" empty 0
    assert_lines_under "empty tree lists no files under the root" "$root" empty
}

test_ancestor_instruction_files_ancestor_claude_md_is_listed() {
    local root
    root="$(new_root ancestor)"
    touch_file "$root/CLAUDE.md"

    run_guard ancestor "$root/a/b"
    assert_exit "ancestor CLAUDE.md with a missing input dir exits 0" ancestor 0
    assert_lines_under "ancestor CLAUDE.md is listed even though a/b was never created" \
        "$root" ancestor "$root/CLAUDE.md"
}

test_ancestor_instruction_files_dot_claude_dir_file_is_listed() {
    local root
    root="$(new_root dotclaude)"
    touch_file "$root/a/.claude/CLAUDE.md"

    run_guard dotclaude "$root/a/b"
    assert_exit "ancestor .claude/CLAUDE.md exits 0" dotclaude 0
    assert_lines_under "ancestor .claude/CLAUDE.md is listed" \
        "$root" dotclaude "$root/a/.claude/CLAUDE.md"
}

test_ancestor_instruction_files_input_dir_itself_is_checked() {
    local root
    root="$(new_root self)"
    touch_file "$root/a/b/CLAUDE.local.md"

    run_guard self "$root/a/b"
    assert_exit "CLAUDE.local.md in the input dir exits 0" self 0
    assert_lines_under "CLAUDE.local.md in the input dir itself is listed" \
        "$root" self "$root/a/b/CLAUDE.local.md"
}

test_ancestor_instruction_files_mixed_tree_lists_nearest_first_in_name_order() {
    local root
    root="$(new_root mixed)"
    touch_file "$root/CLAUDE.md"
    touch_file "$root/a/CLAUDE.md"
    touch_file "$root/a/.claude/CLAUDE.md"
    mkdir -p "$root/a/.claude/rules"
    touch_file "$root/a/CLAUDE.local.md"

    run_guard mixed "$root/a/b"
    assert_exit "mixed tree exits 0" mixed 0
    assert_lines_under "mixed tree lists nearest dir first, then CLAUDE.md, .claude/CLAUDE.md, .claude/rules, CLAUDE.local.md" \
        "$root" mixed \
        "$root/a/CLAUDE.md" \
        "$root/a/.claude/CLAUDE.md" \
        "$root/a/.claude/rules" \
        "$root/a/CLAUDE.local.md" \
        "$root/CLAUDE.md"
}

test_ancestor_instruction_files_claude_rules_dir_is_listed() {
    local root
    root="$(new_root rulesdir)"
    mkdir -p "$root/a/.claude/rules"

    run_guard rulesdir "$root/a/b"
    assert_exit "ancestor .claude/rules directory exits 0" rulesdir 0
    assert_lines_under "ancestor .claude/rules directory is listed" \
        "$root" rulesdir "$root/a/.claude/rules"
}

test_ancestor_instruction_files_claude_rules_regular_file_is_ignored() {
    local root
    root="$(new_root rulesfile)"
    touch_file "$root/a/.claude/rules"

    run_guard rulesfile "$root/a/b"
    assert_exit ".claude/rules as a regular file exits 0" rulesfile 0
    assert_lines_under ".claude/rules as a regular file is not listed" "$root" rulesfile
}

test_ancestor_instruction_files_trailing_slash_input_prints_single_slash_paths() {
    local root
    root="$(new_root slash)"
    touch_file "$root/a/CLAUDE.md"

    run_guard slash "$root/a/"
    assert_exit "trailing-slash input exits 0" slash 0
    assert_lines_under "trailing-slash input prints T/a/CLAUDE.md, not T/a//CLAUDE.md" \
        "$root" slash "$root/a/CLAUDE.md"
}

test_ancestor_instruction_files_relative_input_terminates_with_exit_0() {
    local root
    root="$(new_root relative)"
    mkdir -p "$root/a/b"

    # Only termination and exit status are asserted: the contract does not
    # say what a relative input prints.
    run_in_sourced relative 'cd "$2" && ancestor_instruction_files b' "$root/a"
    assert_exit "relative input terminates (no timeout) with exit 0" relative 0
}

test_ancestor_instruction_files_root_dir_input_terminates_with_exit_0() {
    # Output is host-dependent, so only termination and exit status count.
    run_guard rootdir "/"
    assert_exit "input / terminates (no timeout) with exit 0" rootdir 0
}

test_ancestor_instruction_files_other_names_are_ignored() {
    local root
    root="$(new_root other)"
    touch_file "$root/.claude/settings.json"
    touch_file "$root/README.md"

    # Detect a case-insensitive filesystem instead of assuming: there a
    # lowercase claude.md IS CLAUDE.md, so that part of the case cannot hold.
    local probe="$root/CaseProbe"
    touch_file "$probe"
    if [[ -e "$root/caseprobe" ]]; then
        echo "  [SKIP] lowercase claude.md check: filesystem is case-insensitive"
    else
        touch_file "$root/claude.md"
    fi
    rm -f "$probe"

    run_guard other "$root/a"
    assert_exit "tree with only unrelated names exits 0" other 0
    assert_lines_under "settings.json, README.md and lowercase claude.md are not listed" \
        "$root" other
}

test_ancestor_instruction_files_nonexistent_deep_dir_prints_nothing() {
    local root
    root="$(new_root deep)"

    run_guard deep "$root/does/not/exist/at/all"
    assert_exit "nonexistent deep dir exits 0" deep 0
    assert_lines_under "nonexistent deep dir lists no files under the root" "$root" deep
}

test_source_run_baseline_prints_nothing_and_creates_no_eval_runs_dir() {
    local existed_before=false
    local existed_after=false

    if [[ -e "$EVAL_RUNS_DIR" ]]; then
        existed_before=true
    fi

    run_in_sourced source_only ':'

    if [[ -e "$EVAL_RUNS_DIR" ]]; then
        existed_after=true
    fi

    assert_exit "sourcing the script exits 0" source_only 0
    if [[ ! -s "$OUT_DIR/source_only.out" && ! -s "$OUT_DIR/source_only.err" ]]; then
        pass "sourcing the script prints nothing to stdout or stderr"
    else
        fail "sourcing the script prints nothing to stdout or stderr"
        sed 's/^/      stdout: /' "$OUT_DIR/source_only.out"
        sed 's/^/      stderr: /' "$OUT_DIR/source_only.err"
    fi

    # Only meaningful when the directory was absent beforehand; if it already
    # existed, creation by sourcing cannot be observed.
    if [[ "$existed_before" == true ]]; then
        echo "  [SKIP] $EVAL_RUNS_DIR already existed; not-created check not applicable"
    elif [[ "$existed_after" == false ]]; then
        pass "sourcing the script does not create $EVAL_RUNS_DIR"
    else
        fail "sourcing the script does not create $EVAL_RUNS_DIR"
    fi
}

# file_mode <path>: prints the octal permission bits (GNU stat first, then BSD).
file_mode() {
    stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
}

# host_has_instruction_files_above_root: true when the host has instruction
# files above the temp root. Why: cases that expect "no instruction files"
# from prepare_runs_root or refuse_instruction_files would then fail through
# no fault of the script, and the tests must not depend on the host.
host_has_instruction_files_above_root() {
    run_guard hostscan "$TEST_ROOT"
    [[ -s "$OUT_DIR/hostscan.out" ]]
}

# skip_when_host_contaminated <what>: returns 0 (and prints a SKIP) when the
# host has instruction files above the temp root.
skip_when_host_contaminated() {
    if host_has_instruction_files_above_root; then
        echo "  [SKIP] $1: the host has instruction files above $TEST_ROOT"
        return 0
    fi
    return 1
}

# assert_stderr_contains <description> <name> <needle>
assert_stderr_contains() {
    local description="$1"
    local name="$2"
    local needle="$3"

    if grep -Fq -- "$needle" "$OUT_DIR/$name.err"; then
        pass "$description"
    else
        fail "$description"
        echo "    expected stderr to contain: $needle"
        sed 's/^/      stderr: /' "$OUT_DIR/$name.err"
    fi
}

# assert_true <description> <command...>: passes when the command succeeds.
assert_true() {
    local description="$1"
    shift

    if "$@"; then
        pass "$description"
    else
        fail "$description"
    fi
}

# run_prepare <name> <root>: runs prepare_runs_root <root> in a sourced subshell
# (it may die, which exits).
run_prepare() {
    run_in_sourced "$1" 'prepare_runs_root "$2"' "$2"
}

# run_refuse <name> <dir>: runs refuse_instruction_files <dir>.
run_refuse() {
    run_in_sourced "$1" 'refuse_instruction_files "$2"' "$2"
}

test_prepare_runs_root_instruction_file_above_exits_1_and_creates_nothing() {
    local root
    local runs
    root="$(new_root prep_files)"
    runs="$root/runs"
    touch_file "$root/CLAUDE.md"

    run_prepare prep_files "$runs"
    assert_exit "instruction file above the runs root exits 1" prep_files 1
    assert_stderr_contains "stderr names the instruction file" prep_files "$root/CLAUDE.md"
    assert_true "the runs root is not created" test ! -e "$runs"
}

test_prepare_runs_root_symlink_to_dir_exits_1_and_leaves_target_mode() {
    local root
    local target
    root="$(new_root prep_link)"
    target="$root/target"
    mkdir -p "$target"
    chmod 755 "$target"
    ln -s "$target" "$root/runs"

    if skip_when_host_contaminated "symlink-to-dir case"; then
        return 0
    fi
    run_prepare prep_link "$root/runs"
    assert_exit "runs root that is a symlink to a dir exits 1" prep_link 1
    assert_stderr_contains "stderr mentions symlink" prep_link "symlink"
    assert_true "the link target keeps mode 755" test "$(file_mode "$target")" = 755
}

test_prepare_runs_root_dangling_symlink_exits_1_and_creates_no_target() {
    local root
    root="$(new_root prep_dangling)"
    ln -s "$root/missing" "$root/runs"

    if skip_when_host_contaminated "dangling-symlink case"; then
        return 0
    fi
    run_prepare prep_dangling "$root/runs"
    assert_exit "runs root that is a dangling symlink exits 1" prep_dangling 1
    assert_stderr_contains "stderr mentions symlink" prep_dangling "symlink"
    assert_true "the dangling target is not created" test ! -e "$root/missing"
    assert_true "the symlink is left in place" test -L "$root/runs"
}

test_prepare_runs_root_missing_root_is_created_with_mode_700() {
    local root
    root="$(new_root prep_fresh)"

    if skip_when_host_contaminated "fresh-root case"; then
        return 0
    fi
    run_prepare prep_fresh "$root/runs"
    assert_exit "fresh runs root exits 0" prep_fresh 0
    assert_true "the runs root is a directory" test -d "$root/runs"
    assert_true "the runs root has mode 700" test "$(file_mode "$root/runs")" = 700
}

test_prepare_runs_root_existing_mode_755_root_ends_at_mode_700() {
    local root
    root="$(new_root prep_existing)"
    mkdir -p "$root/runs"
    chmod 755 "$root/runs"

    if skip_when_host_contaminated "existing-root case"; then
        return 0
    fi
    run_prepare prep_existing "$root/runs"
    assert_exit "existing runs root owned by you exits 0" prep_existing 0
    assert_true "the existing runs root is tightened from 755 to 700" \
        test "$(file_mode "$root/runs")" = 700
}

test_refuse_instruction_files_files_present_exits_1_naming_them() {
    local root
    root="$(new_root refuse_files)"
    touch_file "$root/CLAUDE.md"
    touch_file "$root/a/.claude/CLAUDE.md"

    run_refuse refuse_files "$root/a/b"
    assert_exit "instruction files above the dir exit 1" refuse_files 1
    assert_stderr_contains "stderr names T/CLAUDE.md" refuse_files "$root/CLAUDE.md"
    assert_stderr_contains "stderr names T/a/.claude/CLAUDE.md" refuse_files "$root/a/.claude/CLAUDE.md"
}

test_refuse_instruction_files_none_present_exits_0_silently() {
    local root
    root="$(new_root refuse_none)"

    if skip_when_host_contaminated "no-files case"; then
        return 0
    fi
    run_refuse refuse_none "$root/a/b"
    assert_exit "no instruction files exits 0" refuse_none 0
    if [[ ! -s "$OUT_DIR/refuse_none.out" && ! -s "$OUT_DIR/refuse_none.err" ]]; then
        pass "no instruction files prints nothing to stdout or stderr"
    else
        fail "no instruction files prints nothing to stdout or stderr"
        sed 's/^/      stdout: /' "$OUT_DIR/refuse_none.out"
        sed 's/^/      stderr: /' "$OUT_DIR/refuse_none.err"
    fi
}

# Executes the script (not sources it) with a bad flag. main() calls
# parse_args first, and parse_args exits 2 on an unknown flag before preflight,
# so this starts nothing. Why: proves executing the file still reaches main
# after the sourcing guard was added.
test_run_baseline_bad_flag_exits_2_before_any_work() {
    local rc=0

    perl -e 'alarm shift; exec @ARGV' "$TIMEOUT_SECONDS" \
        env HOME="$FAKE_HOME" "$SCRIPT_UNDER_TEST" --nope \
        >"$OUT_DIR/badflag.out" 2>"$OUT_DIR/badflag.err" || rc=$?
    printf '%s\n' "$rc" >"$OUT_DIR/badflag.rc"

    assert_exit "executing the script with --nope exits 2 (usage)" badflag 2
}

# snapshot_castor must see uncommitted files under agents/. Why: --plugin-dir
# loads agents/, so an edit there during a baseline would otherwise be recorded
# as castor_dirty=false (spec 3.2.4). A clean repo is checked first so the
# dirty result can only come from the agents/ file.
test_snapshot_castor_dirty_agents_file_marks_dirty() {
    local root
    local repo
    root="$(new_root snap_agents)"
    repo="$root/repo"
    mkdir -p "$repo"
    git -C "$repo" init -q
    git -C "$repo" config user.email "test@example.invalid"
    git -C "$repo" config user.name "test"
    git -C "$repo" config commit.gpgsign false
    printf 'x\n' >"$repo/seed.txt"
    git -C "$repo" add seed.txt
    git -C "$repo" commit -q -m "seed"

    run_in_sourced snap_clean \
        'CASTOR_ROOT="$2"; snapshot_castor; echo "PLUGIN_DIRTY=$PLUGIN_DIRTY"' "$repo"
    assert_exit "snapshot_castor on a clean repo exits 0" snap_clean 0
    assert_true "a clean repo reports PLUGIN_DIRTY=false" \
        grep -Fqx "PLUGIN_DIRTY=false" "$OUT_DIR/snap_clean.out"

    touch_file "$repo/agents/x.md"
    run_in_sourced snap_agents \
        'CASTOR_ROOT="$2"; snapshot_castor; echo "PLUGIN_DIRTY=$PLUGIN_DIRTY"' "$repo"
    assert_exit "snapshot_castor with an uncommitted agents/x.md exits 0" snap_agents 0
    assert_true "an uncommitted agents/x.md reports PLUGIN_DIRTY=true" \
        grep -Fqx "PLUGIN_DIRTY=true" "$OUT_DIR/snap_agents.out"
}

# snapshot_castor must also see uncommitted files under shared/. Why: castor-config
# and the shared rubrics are read by agents at run time, so an edit there during
# a baseline would otherwise be recorded as castor_dirty=false.
test_snapshot_castor_dirty_shared_file_marks_dirty() {
    local root
    local repo
    root="$(new_root snap_shared)"
    repo="$root/repo"
    mkdir -p "$repo"
    git -C "$repo" init -q
    git -C "$repo" config user.email "test@example.invalid"
    git -C "$repo" config user.name "test"
    git -C "$repo" config commit.gpgsign false
    printf 'x\n' >"$repo/seed.txt"
    git -C "$repo" add seed.txt
    git -C "$repo" commit -q -m "seed"

    run_in_sourced snap_shared_clean \
        'CASTOR_ROOT="$2"; snapshot_castor; echo "PLUGIN_DIRTY=$PLUGIN_DIRTY"' "$repo"
    assert_exit "snapshot_castor on a clean repo (shared check) exits 0" snap_shared_clean 0
    assert_true "a clean repo reports PLUGIN_DIRTY=false (shared check)" \
        grep -Fqx "PLUGIN_DIRTY=false" "$OUT_DIR/snap_shared_clean.out"

    touch_file "$repo/shared/x"
    run_in_sourced snap_shared \
        'CASTOR_ROOT="$2"; snapshot_castor; echo "PLUGIN_DIRTY=$PLUGIN_DIRTY"' "$repo"
    assert_exit "snapshot_castor with an uncommitted shared/x exits 0" snap_shared 0
    assert_true "an uncommitted shared/x reports PLUGIN_DIRTY=true" \
        grep -Fqx "PLUGIN_DIRTY=true" "$OUT_DIR/snap_shared.out"
}
echo "run-baseline guard tests"

test_ancestor_instruction_files_empty_tree_prints_nothing
test_ancestor_instruction_files_ancestor_claude_md_is_listed
test_ancestor_instruction_files_dot_claude_dir_file_is_listed
test_ancestor_instruction_files_input_dir_itself_is_checked
test_ancestor_instruction_files_mixed_tree_lists_nearest_first_in_name_order
test_ancestor_instruction_files_claude_rules_dir_is_listed
test_ancestor_instruction_files_claude_rules_regular_file_is_ignored
test_ancestor_instruction_files_other_names_are_ignored
test_ancestor_instruction_files_nonexistent_deep_dir_prints_nothing
test_ancestor_instruction_files_trailing_slash_input_prints_single_slash_paths
test_ancestor_instruction_files_relative_input_terminates_with_exit_0
test_ancestor_instruction_files_root_dir_input_terminates_with_exit_0
test_prepare_runs_root_instruction_file_above_exits_1_and_creates_nothing
test_prepare_runs_root_symlink_to_dir_exits_1_and_leaves_target_mode
test_prepare_runs_root_dangling_symlink_exits_1_and_creates_no_target
test_prepare_runs_root_missing_root_is_created_with_mode_700
test_prepare_runs_root_existing_mode_755_root_ends_at_mode_700
test_refuse_instruction_files_files_present_exits_1_naming_them
test_refuse_instruction_files_none_present_exits_0_silently
test_run_baseline_bad_flag_exits_2_before_any_work
test_source_run_baseline_prints_nothing_and_creates_no_eval_runs_dir
test_snapshot_castor_dirty_agents_file_marks_dirty
test_snapshot_castor_dirty_shared_file_marks_dirty

if [[ "$FAILURES" -gt 0 ]]; then
    echo "STATUS: FAILED ($FAILURES failure(s))"
    exit 1
fi

echo "STATUS: PASSED"
