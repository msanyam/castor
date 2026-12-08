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

# ---------------------------------------------------------------------------
# Task 5.1 guards: drift, baseline write, preflight token and claude, host stats.
# Every fake binary lives under $TEST_ROOT (via new_root), which the EXIT trap
# above removes after its safety check. Nothing here runs a real claude, reaches
# the network, or touches /Users/Shared: only the functions are called, never
# main. Why: each guard protects paid eval runs or secrets, and a suite that
# needs real services is broken.
# ---------------------------------------------------------------------------

command -v jq >/dev/null 2>&1 || die "jq is required"

# assert_stderr_not_contains <description> <name> <needle>
assert_stderr_not_contains() {
    local description="$1"
    local name="$2"
    local needle="$3"

    if grep -Fq -- "$needle" "$OUT_DIR/$name.err"; then
        fail "$description"
        echo "    expected stderr NOT to contain: $needle"
        sed 's/^/      stderr: /' "$OUT_DIR/$name.err"
    else
        pass "$description"
    fi
}

# assert_stdout_has_line <description> <name> <line>
assert_stdout_has_line() {
    local description="$1"
    local name="$2"
    local line="$3"

    if grep -Fqx -- "$line" "$OUT_DIR/$name.out"; then
        pass "$description"
    else
        fail "$description"
        echo "    expected stdout to have the line: $line"
        sed 's/^/      stdout: /' "$OUT_DIR/$name.out"
    fi
}

# make_seed_repo <repo>: a git repo with one commit and no plugin paths.
make_seed_repo() {
    local repo="$1"

    mkdir -p "$repo"
    git -C "$repo" init -q
    git -C "$repo" config user.email "test@example.invalid"
    git -C "$repo" config user.name "test"
    git -C "$repo" config commit.gpgsign false
    printf 'x\n' >"$repo/seed.txt"
    git -C "$repo" add seed.txt
    git -C "$repo" commit -q -m "seed"
}

# write_meta_fixture <work> <castor_dirty: true|false>: the meta.json that
# write_meta would have left, reduced to the field check_drift edits.
write_meta_fixture() {
    mkdir -p "$1"
    jq -n --argjson dirty "$2" '{castor_dirty: $dirty}' >"$1/meta.json"
}

# meta_castor_dirty <work>: prints the castor_dirty value in <work>/meta.json.
meta_castor_dirty() {
    jq -r '.castor_dirty' "$1/meta.json"
}

# run_drift <name> <repo> <work> [mutation]: mirrors main. snapshot_castor takes
# the start state, <mutation> (a shell snippet, default no-op) changes the repo,
# then check_drift runs. Stdout carries start_dirty=/end_dirty= so a case can
# prove its starting state instead of assuming it.
run_drift() {
    run_in_sourced "$1" \
        'CASTOR_ROOT="$2"; WORK="$3"; snapshot_castor; echo "start_dirty=$PLUGIN_DIRTY"; eval "$4"; check_drift; echo "end_dirty=$PLUGIN_DIRTY"' \
        "$2" "$3" "${4:-:}"
}

# check_drift: a moved HEAD must mark the baseline dirty and warn. Why: a run
# takes hours on a live worktree, and "dirty: no" must mean "unchanged".
test_check_drift_head_moved_marks_dirty_and_warns() {
    local root repo work
    root="$(new_root drift_head)"
    repo="$root/repo"
    work="$root/work"
    make_seed_repo "$repo"
    write_meta_fixture "$work" false

    run_drift drift_head "$repo" "$work" \
        'git -C "$CASTOR_ROOT" commit --allow-empty -q -m moved'
    assert_exit "check_drift after a new commit exits 0" drift_head 0
    assert_stdout_has_line "the run started clean" drift_head "start_dirty=false"
    assert_true "meta.json castor_dirty becomes true when HEAD moved" \
        test "$(meta_castor_dirty "$work")" = true
    assert_stderr_contains "a warning is printed when HEAD moved" drift_head "warning"
}

# check_drift: clean at start, dirty plugin path at the end. Why: an uncommitted
# edit under a loaded path changes what the agent ran against.
test_check_drift_clean_to_dirty_warns() {
    local root repo work
    root="$(new_root drift_dirty)"
    repo="$root/repo"
    work="$root/work"
    make_seed_repo "$repo"
    write_meta_fixture "$work" false

    run_drift drift_dirty "$repo" "$work" \
        'mkdir -p "$CASTOR_ROOT/shared" && : >"$CASTOR_ROOT/shared/x"'
    assert_exit "check_drift after a clean-to-dirty change exits 0" drift_dirty 0
    assert_stdout_has_line "the run started clean" drift_dirty "start_dirty=false"
    assert_stdout_has_line "the run ended dirty" drift_dirty "end_dirty=true"
    assert_true "meta.json castor_dirty becomes true when the tree went dirty" \
        test "$(meta_castor_dirty "$work")" = true
    assert_stderr_contains "a warning is printed when the tree went dirty" drift_dirty "warning"
}

# check_drift: a run that started dirty and stayed dirty at the same HEAD did
# not drift. Why: write_meta already recorded castor_dirty=true, so a warning
# would claim a change that did not happen and cry wolf on every dirty-tree run.
test_check_drift_dirty_at_start_and_end_no_warning() {
    local root repo work
    root="$(new_root drift_both)"
    repo="$root/repo"
    work="$root/work"
    make_seed_repo "$repo"
    touch_file "$repo/shared/x"
    write_meta_fixture "$work" true

    run_drift drift_both "$repo" "$work"
    assert_exit "check_drift on an unchanged dirty tree exits 0" drift_both 0
    # Proves the case is not vacuous: both snapshots really saw a dirty tree.
    assert_stdout_has_line "the run started dirty" drift_both "start_dirty=true"
    assert_stdout_has_line "the run ended dirty" drift_both "end_dirty=true"
    assert_stderr_not_contains "no warning is printed" drift_both "warning"
    assert_true "meta.json castor_dirty stays true" \
        test "$(meta_castor_dirty "$work")" = true
}

# check_drift: the warning must name every watched path, including shared/.
# Why: shared/ is loaded by agents at run time, so a human reading the warning
# must be told it is watched. The paths are joined by "/" per the plan.
test_check_drift_warning_names_shared() {
    local root repo work
    root="$(new_root drift_names)"
    repo="$root/repo"
    work="$root/work"
    make_seed_repo "$repo"
    write_meta_fixture "$work" false

    run_drift drift_names "$repo" "$work" \
        'mkdir -p "$CASTOR_ROOT/shared" && : >"$CASTOR_ROOT/shared/x"'
    assert_stderr_contains "the warning names shared" drift_names "shared"
    assert_stderr_contains "the warning lists the paths joined by / in PLUGIN_PATHS order" \
        drift_names "skills/agents/hooks/shared/.claude-plugin"
}

# write_baseline: a failed summarize must leave no .baseline.* temp file behind
# and exit 1. Why: a leftover tmp file in the tracked docs/evals tree poisons
# the next run. The stub summarize-baseline records that it ran, which proves
# write_baseline got as far as creating its tmp file.
test_write_baseline_summarize_failure_leaves_no_tmp() {
    local root castor work baseline_dir
    root="$(new_root wb_fail)"
    castor="$root/castor"
    work="$root/work"
    baseline_dir="$castor/docs/evals"
    mkdir -p "$castor/scripts/evals" "$work"
    {
        printf '%s\n' '#!/usr/bin/env bash'
        printf '%s\n' ': >"$(dirname "$0")/ran"'
        printf '%s\n' 'exit 1'
    } >"$castor/scripts/evals/summarize-baseline"
    chmod +x "$castor/scripts/evals/summarize-baseline"

    run_in_sourced wb_fail \
        'CASTOR_ROOT="$2"; WORK="$3"; BASELINE="$2/docs/evals/baseline-test.md"; write_baseline' \
        "$castor" "$work"
    assert_exit "write_baseline with a failing summarize exits 1" wb_fail 1
    assert_true "the stub summarize-baseline was reached" \
        test -e "$castor/scripts/evals/ran"
    assert_true "the baseline directory exists" test -d "$baseline_dir"
    assert_true "no .baseline.* tmp file is left behind" \
        test -z "$(find "$baseline_dir" -maxdepth 1 -name '.baseline.*')"
    assert_true "no baseline file is written" test ! -e "$baseline_dir/baseline-test.md"
    assert_stderr_contains "stderr names the work dir for the manual rerun" wb_fail "$work"
}

# refuse_existing_baseline: an existing file dies naming it, a missing one passes.
# Why: a smoke run must not clobber the committed baseline. The missing-file
# case stops an always-die implementation from passing.
test_refuse_existing_baseline_existing_file_dies() {
    local root baseline
    root="$(new_root rb_exists)"
    baseline="$root/baseline.md"
    printf 'committed\n' >"$baseline"

    run_in_sourced rb_exists 'BASELINE="$2"; refuse_existing_baseline' "$baseline"
    assert_exit "an existing baseline file exits 1" rb_exists 1
    assert_stderr_contains "stderr names the existing baseline path" rb_exists "$baseline"
    assert_true "the existing baseline is left untouched" \
        test "$(cat "$baseline")" = committed

    run_in_sourced rb_work 'BASELINE="$2"; refuse_existing_baseline "$3"' "$baseline" "$root/work"
    assert_stderr_contains "with a work dir, stderr names the manual summarize command" \
        rb_work "scripts/evals/summarize-baseline $root/work"

    run_in_sourced rb_missing 'BASELINE="$2"; refuse_existing_baseline' "$root/missing.md"
    assert_exit "a missing baseline file exits 0" rb_missing 0
}

# make_evals_dir <dir> [env-file-line]: an evals dir, with a .env holding the
# line when one is given.
make_evals_dir() {
    mkdir -p "$1"
    if [[ $# -ge 2 ]]; then
        printf '%s\n' "$2" >"$1/.env"
    fi
}

# make_fake_bin <dir>: instant-exit stand-ins for the preflight tools (bun,
# gauntlet, tmux, claude). jq stays the real one.
make_fake_bin() {
    local name

    mkdir -p "$1"
    for name in bun gauntlet tmux claude; do
        printf '#!/bin/sh\nexit 0\n' >"$1/$name"
        chmod +x "$1/$name"
    done
}

# run_oauth <name> <evals_dir> [env_token]: runs oauth_token_configured with the
# host's CLAUDE_CODE_OAUTH_TOKEN removed, so only the given inputs count.
run_oauth() {
    run_in_sourced "$1" \
        'unset CLAUDE_CODE_OAUTH_TOKEN; EVALS_DIR="$2"; if [ -n "${3:-}" ]; then export CLAUDE_CODE_OAUTH_TOKEN="$3"; fi; oauth_token_configured' \
        "$2" "${3:-}"
}

# run_preflight <name> <evals_dir> <fake_bin_dir>: runs preflight with the fake
# tools first on PATH and no token in the environment.
run_preflight() {
    run_in_sourced "$1" \
        'unset CLAUDE_CODE_OAUTH_TOKEN; EVALS_DIR="$2"; PATH="$3:$PATH"; preflight' \
        "$2" "$3"
}

# make_token <length>: prints a fake subscription token of exactly that many
# characters (the sk-ant-oat01- prefix, then x). Built at run time so no token-
# shaped literal sits in this file. Why: the P4 floor is a length check, so the
# fixtures must be able to sit exactly on both sides of it.
make_token() {
    awk -v n="$1" 'BEGIN { s = "sk-ant-oat01-"; while (length(s) < n) s = s "x"; print s }'
}

# put_env_file <evals_dir> <file name> <line>: writes one line into
# <evals_dir>/<file name> (.env or .env.local), creating the dir.
put_env_file() {
    mkdir -p "$1"
    printf '%s\n' "$3" >"$1/$2"
}

# Length of every "valid" fixture token: at least the 50-character floor, near
# the 108 of a real one.
VALID_TOKEN_LEN=108

# oauth_token_configured: a placeholder token fails. Why: on 2026-11-08
# evals/.env held a 7-character placeholder that would have failed only after
# staging, inside every paid run. The function result is checked directly, and
# preflight is run to check the message names the sk-ant-oat prefix (the die
# lives in preflight, not in the function) without printing the token.
test_oauth_token_configured_placeholder_fails() {
    local root bad good fakebin
    root="$(new_root oauth_placeholder)"
    bad="$root/bad"
    good="$root/good"
    fakebin="$root/fakebin"
    make_evals_dir "$bad" 'CLAUDE_CODE_OAUTH_TOKEN=xxxxxxx'
    make_evals_dir "$good" "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"
    make_fake_bin "$fakebin"

    run_oauth oauth_placeholder "$bad"
    assert_exit "a placeholder token in .env is rejected (exit 1)" oauth_placeholder 1

    run_preflight pf_placeholder "$bad" "$fakebin"
    assert_exit "preflight with a placeholder token exits 1" pf_placeholder 1
    assert_stderr_contains "the preflight message names the sk-ant-oat prefix" \
        pf_placeholder "sk-ant-oat"
    assert_stderr_not_contains "the preflight message does not print the token" \
        pf_placeholder "xxxxxxx"

    # Control: the same fake tools pass preflight with a real-looking token, so
    # the failure above comes from the token and not from a missing tool.
    run_preflight pf_good "$good" "$fakebin"
    assert_exit "control: preflight with an sk-ant-oat token in .env exits 0" pf_good 0
}

# oauth_token_configured: a token set only in evals/.env passes. Why: bun loads
# that file for the harness, so a token there is a configured token. The quoted
# form is covered because the sed strips the opening quote.
test_oauth_token_configured_env_file_token_passes() {
    local root plain quoted
    root="$(new_root oauth_file)"
    plain="$root/plain"
    quoted="$root/quoted"
    make_evals_dir "$plain" "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"
    make_evals_dir "$quoted" "CLAUDE_CODE_OAUTH_TOKEN=\"$(make_token "$VALID_TOKEN_LEN")\""

    run_oauth oauth_file "$plain"
    assert_exit "an sk-ant-oat token only in .env passes (exit 0)" oauth_file 0

    run_oauth oauth_file_quoted "$quoted"
    assert_exit "a double-quoted sk-ant-oat token in .env passes (exit 0)" oauth_file_quoted 0
}

# oauth_token_configured: an exported value wins over .env. Why: bun does not
# override an exported variable with the .env value, so the exported one is
# what the harness uses. The reverse case (bad env, good file) proves "wins"
# rather than "either passes".
test_oauth_token_configured_env_overrides_file() {
    local root placeholder good
    root="$(new_root oauth_override)"
    placeholder="$root/placeholder"
    good="$root/good"
    make_evals_dir "$placeholder" 'CLAUDE_CODE_OAUTH_TOKEN=xxxxxxx'
    make_evals_dir "$good" "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"

    run_oauth oauth_env_good "$placeholder" "$(make_token "$VALID_TOKEN_LEN")"
    assert_exit "an exported sk-ant-oat token passes over a placeholder .env" oauth_env_good 0

    run_oauth oauth_env_bad "$good" "xxxxxxx"
    assert_exit "an exported placeholder fails even when .env holds a good token" oauth_env_bad 1
}

# assert_stderr_matches <description> <name> <extended regex>
assert_stderr_matches() {
    local description="$1"
    local name="$2"
    local pattern="$3"

    if grep -Eq -- "$pattern" "$OUT_DIR/$name.err"; then
        pass "$description"
    else
        fail "$description"
        echo "    expected stderr to match: $pattern"
        sed 's/^/      stderr: /' "$OUT_DIR/$name.err"
    fi
}

# oauth_token_configured (P4): bun loads .env.local over .env (verified with bun
# 1.4.4), so the token is read from .env.local first. Why: a token only in
# .env.local is a configured token, and checking only .env checks the wrong file.
test_oauth_token_configured_env_local_only_passes() {
    local root only
    root="$(new_root oauth_local_only)"
    only="$root/only"
    put_env_file "$only" .env.local "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"

    run_oauth oauth_local_only "$only"
    assert_exit "a valid token only in .env.local passes (exit 0)" oauth_local_only 0
}

# oauth_token_configured (P4): .env.local wins over .env in both directions.
# Why: a short stub in .env.local overrides a good .env and fails inside every
# paid run, so passing on the .env token would be a false green. The reverse
# direction stops an implementation that merely prefers .env.
test_oauth_token_configured_env_local_wins_over_env() {
    local root stub_local good_local
    root="$(new_root oauth_local_wins)"
    stub_local="$root/stub_local"
    good_local="$root/good_local"
    put_env_file "$stub_local" .env "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"
    put_env_file "$stub_local" .env.local 'CLAUDE_CODE_OAUTH_TOKEN=xxxxxxx'
    put_env_file "$good_local" .env 'CLAUDE_CODE_OAUTH_TOKEN=xxxxxxx'
    put_env_file "$good_local" .env.local "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"

    run_oauth oauth_local_stub "$stub_local"
    assert_exit "a stub in .env.local fails even when .env holds a valid token" oauth_local_stub 1

    run_oauth oauth_local_good "$good_local"
    assert_exit "a valid .env.local passes even when .env holds a stub" oauth_local_good 0
}

# oauth_token_configured (P4): a .env.local that does not define the key falls
# through to .env, as bun does. Why: bun loads .env.local over .env, so
# checking only .env checks the wrong file. The both-missing control stops an
# always-pass implementation.
test_oauth_token_configured_env_local_without_key_falls_through() {
    local root through none
    root="$(new_root oauth_fallthrough)"
    through="$root/through"
    none="$root/none"
    put_env_file "$through" .env "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"
    put_env_file "$through" .env.local 'OTHER_SETTING=1'
    put_env_file "$none" .env 'OTHER_SETTING=1'
    put_env_file "$none" .env.local 'OTHER_SETTING=2'

    run_oauth oauth_fallthrough "$through"
    assert_exit "a .env.local without the key falls through to a valid .env" oauth_fallthrough 0

    run_oauth oauth_neither "$none"
    assert_exit "control: neither file defines the key (exit 1)" oauth_neither 1
}

# oauth_token_configured (P4): the 50-character floor, on both sides, bare and
# double-quoted. Why: a prefix-only check passes a short stub that fails inside
# every paid run. The quoted 49 case proves the closing quote is not counted: a
# check that measured the value with its closing quote would see 50 and pass.
test_oauth_token_configured_length_floor_is_50_characters() {
    local root len form line
    root="$(new_root oauth_floor)"

    for len in 50 49; do
        for form in bare quoted; do
            if [[ "$form" == bare ]]; then
                line="CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$len")"
            else
                line="CLAUDE_CODE_OAUTH_TOKEN=\"$(make_token "$len")\""
            fi
            put_env_file "$root/$form-$len" .env "$line"
            run_oauth "oauth_floor_${form}_$len" "$root/$form-$len"
        done
    done

    # The fixtures really have the lengths the case names claim.
    assert_true "the 50-character fixture is 50 characters" \
        test "$(make_token 50 | tr -d '\n' | wc -c | tr -d ' ')" = 50
    assert_true "the 49-character fixture is 49 characters" \
        test "$(make_token 49 | tr -d '\n' | wc -c | tr -d ' ')" = 49

    assert_exit "a bare 50-character token passes" oauth_floor_bare_50 0
    assert_exit "a bare 49-character token fails" oauth_floor_bare_49 1
    assert_exit "a double-quoted 50-character token passes" oauth_floor_quoted_50 0
    assert_exit "a double-quoted 49-character token fails (closing quote not counted)" \
        oauth_floor_quoted_49 1
}

# oauth_token_configured (P4): an exported valid token passes while both files
# hold stubs. Why: bun does not override an exported variable, so the exported
# value is what the harness uses and the stub files are irrelevant.
test_oauth_token_configured_exported_token_beats_stub_files() {
    local root stubs
    root="$(new_root oauth_export_stubs)"
    stubs="$root/stubs"
    put_env_file "$stubs" .env 'CLAUDE_CODE_OAUTH_TOKEN=xxxxxxx'
    put_env_file "$stubs" .env.local 'CLAUDE_CODE_OAUTH_TOKEN=xxxxxxx'

    run_oauth oauth_export_stubs "$stubs" "$(make_token "$VALID_TOKEN_LEN")"
    assert_exit "an exported valid token passes over stub .env and .env.local" oauth_export_stubs 0
}

# preflight (P4): the token die names the sources and both rules, and never the
# token. Why: the human fixing it must know .env.local is read first and what
# the floor is; a die that names only .env sends them to the wrong file. The
# wording of the floor is not frozen in the spec, so "50 characters" and
# "50-character" both count.
test_preflight_short_token_die_names_sources_and_rules() {
    local root short fakebin short_token
    root="$(new_root pf_token_msg)"
    short="$root/short"
    fakebin="$root/fakebin"
    short_token="$(make_token 49)"
    put_env_file "$short" .env "CLAUDE_CODE_OAUTH_TOKEN=$short_token"
    make_fake_bin "$fakebin"

    run_preflight pf_token_msg "$short" "$fakebin"
    assert_exit "preflight with a 49-character token exits 1" pf_token_msg 1
    assert_stderr_contains "the die message names .env.local" pf_token_msg ".env.local"
    # Strip every .env.local first so the remaining ".env" is the plain file.
    if sed 's/\.env\.local//g' "$OUT_DIR/pf_token_msg.err" | grep -Fq -- ".env"; then
        pass "the die message names .env separately from .env.local"
    else
        fail "the die message names .env separately from .env.local"
        sed 's/^/      stderr: /' "$OUT_DIR/pf_token_msg.err"
    fi
    assert_stderr_contains "the die message names the sk-ant-oat prefix rule" pf_token_msg "sk-ant-oat"
    assert_stderr_matches "the die message names the 50-character floor" \
        pf_token_msg '(^|[^0-9])50[ -]char'
    assert_stderr_not_contains "the die message does not print the token" pf_token_msg "$short_token"
}

# claude_responds: a claude that hangs on --version fails within the bound. Why:
# on 2026-11-08 a Homebrew claude hung at exec and made a run indeterminate
# after 4.5 minutes of paid grader time. The function waits up to 10s, so the
# harness alarm is raised to 40s for this case only: exit 1 means it gave up on
# its own, 142 means the alarm had to kill it. Why 40s: a 15s alarm around the
# 10s real wait left a 1.5x margin, which flaked under load. The fake claude
# execs sleep so the function's kill reaches the sleeper and nothing outlives
# the test. P5: a timeout returns 124, the timeout status, not 1, so an
# early failure's own status stays distinguishable from it.
test_claude_responds_hung_claude_fails() {
    local root hung ok saved
    root="$(new_root claude_hung)"
    hung="$root/hung"
    ok="$root/ok"
    mkdir -p "$hung" "$ok"
    printf '#!/bin/sh\nexec sleep 30\n' >"$hung/claude"
    printf '#!/bin/sh\nexit 0\n' >"$ok/claude"
    chmod +x "$hung/claude" "$ok/claude"

    # Control: a claude that answers passes, so "always fail" cannot satisfy this.
    run_in_sourced claude_ok 'PATH="$2:$PATH"; claude_responds' "$ok"
    assert_exit "a claude that answers --version passes (exit 0)" claude_ok 0

    saved="$TIMEOUT_SECONDS"
    TIMEOUT_SECONDS=40
    run_in_sourced claude_hung 'PATH="$2:$PATH"; claude_responds' "$hung"
    TIMEOUT_SECONDS="$saved"
    assert_exit "a claude that hangs on --version fails with exit 124 before the 40s alarm" claude_hung 124
}

# run_preflight_stubbed <name> <evals_dir> <fake_bin_dir> <snippet>: like
# run_preflight, with <snippet> evaluated first (to stub a function).
run_preflight_stubbed() {
    run_in_sourced "$1" \
        'unset CLAUDE_CODE_OAUTH_TOKEN; EVALS_DIR="$2"; PATH="$3:$PATH"; eval "$4"; preflight' \
        "$2" "$3" "$4"
}

# claude_responds and preflight (P5): an early failure is reported as its own
# status, not as a timeout. Why: a claude that exits non-zero at once is broken,
# not slow, and "did not answer within 10s" sends the human to the wrong fix.
# The timeout wording is checked with claude_responds stubbed to return 124, so
# this case adds no second 10s sleeper; the real 124 comes from the hung case
# above.
test_preflight_claude_failure_wording_matches_cause() {
    local root early evals fakebin
    root="$(new_root claude_early)"
    early="$root/early"
    evals="$root/evals"
    fakebin="$root/fakebin"
    mkdir -p "$early"
    printf '#!/bin/sh\nexit 3\n' >"$early/claude"
    chmod +x "$early/claude"
    make_evals_dir "$evals" "CLAUDE_CODE_OAUTH_TOKEN=$(make_token "$VALID_TOKEN_LEN")"
    make_fake_bin "$fakebin"

    # claude_responds passes the child's own status through.
    run_in_sourced claude_early 'PATH="$2:$PATH"; claude_responds' "$early"
    assert_exit "a claude that exits 3 at once makes claude_responds return 3" claude_early 3

    # preflight with the early-failing claude first on PATH.
    run_preflight pf_claude_early "$evals" "$early:$fakebin"
    assert_exit "preflight with a claude that exits 3 exits 1" pf_claude_early 1
    assert_stderr_contains "the message says the claude exited with status 3" \
        pf_claude_early "exited with status 3"
    assert_stderr_not_contains "the message does not blame a 10s timeout" \
        pf_claude_early "did not answer within 10s"

    # preflight when claude_responds reports a timeout.
    run_preflight_stubbed pf_claude_timeout "$evals" "$fakebin" 'claude_responds() { return 124; }'
    assert_exit "preflight with a timed-out claude exits 1" pf_claude_timeout 1
    assert_stderr_contains "the message says the claude did not answer within 10s" \
        pf_claude_timeout "did not answer within 10s"
    assert_stderr_not_contains "the timeout message does not claim an exit status" \
        pf_claude_timeout "exited with status"

    # Control: with an answering claude and a valid token, preflight passes, so
    # the failures above come from claude and not from a missing tool or token.
    run_preflight pf_claude_ok "$evals" "$fakebin"
    assert_exit "control: preflight with an answering claude and a valid token exits 0" pf_claude_ok 0
}

# assert_stdout_lacks_line <description> <name> <line>
assert_stdout_lacks_line() {
    local description="$1"
    local name="$2"
    local line="$3"

    if grep -Fqx -- "$line" "$OUT_DIR/$name.out"; then
        fail "$description"
        echo "    expected stdout NOT to have the line: $line"
        sed 's/^/      stdout: /' "$OUT_DIR/$name.out"
    else
        pass "$description"
    fi
}

# make_marker_bun <dir> <marker>: a fake bun that records it ran by creating
# <marker>, then exits 0. Why: the real bun starts a paid quorum run.
make_marker_bun() {
    mkdir -p "$1"
    printf '#!/bin/sh\n: > "%s"\n' "$2" >"$1/bun"
    chmod +x "$1/bun"
}

# Snippet for run_trial_case: stubs the host probes write_host_stats reads, so
# the real function runs against fixed numbers on any OS. uname is stubbed to
# Darwin so run_trial takes the host-stats branch everywhere. The instruction
# file walk is stubbed out so a CLAUDE.md on the host cannot make run_trial die
# for an unrelated reason (it has its own tests above).
# shellcheck disable=SC2016 # expanded by the sourced shell, not here
RUN_TRIAL_STUBS='
uname() { echo Darwin; }
pagesize() { echo 16384; }
vm_stat() { printf "Pages free:  100.\nPages inactive:  200.\nPages speculative:  50.\n"; }
sysctl() {
  case "$2" in
    vm.swapusage) echo "total = 10240.00M  used = 9094.06M  free = 1146.00M  (encrypted)" ;;
    vm.loadavg) echo "{ 1.50 1.20 1.00 }" ;;
    hw.memsize) echo 17179869184 ;;
    kern.maxproc) echo 8000 ;;
    *) return 1 ;;
  esac
}
ps() { printf "1\n2\n3\n"; }
df() { printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/x 1000 400 600 40%% /\n"; }
refuse_instruction_files() { :; }
'

# run_trial_case <name> <work> <fakebin> [extra snippet]: mirrors main's call
# site. errexit is on and run_trial sits on the left of ||, which is the
# context where bash ignores set -e inside the function. Stdout carries DIED
# when run_trial returned non-zero.
run_trial_case() {
    run_in_sourced "$1" \
        "$RUN_TRIAL_STUBS"'WORK="$2"; EVALS_DIR="$2"; SCENARIOS=""; TRIALS=1; PATH="$3:$PATH"; eval "$4"; set -e; run_trial 1 || echo DIED' \
        "$2" "$3" "${4:-:}"
}

# run_trial: a failing host-stats step must stop the trial before bun starts.
# Why: main calls `run_trial "$t" || die ...`, and bash ignores set -e inside a
# function on the left of ||, so a failing write_host_stats used to fall through
# and start the paid bun trial. Driving main would touch /Users/Shared; run_trial
# alone does not.
test_run_trial_host_stats_failure_does_not_start_bun() {
    local root work fakebin marker

    # Case 1: write_host_stats is stubbed to fail.
    root="$(new_root rt_stub_fail)"
    work="$root/work"
    fakebin="$root/bin"
    marker="$root/bun-ran"
    mkdir -p "$work"
    make_marker_bun "$fakebin" "$marker"
    run_trial_case rt_stub_fail "$work" "$fakebin" 'write_host_stats() { return 1; }'
    assert_stdout_has_line "a failing write_host_stats makes run_trial return non-zero" rt_stub_fail DIED
    assert_true "bun does not start after a failing write_host_stats" test ! -e "$marker"

    # Case 2: the real write_host_stats, whose final jq write fails because the
    # output path is a directory.
    root="$(new_root rt_write_fail)"
    work="$root/work"
    fakebin="$root/bin"
    marker="$root/bun-ran"
    mkdir -p "$work/host-stats-1.json"
    make_marker_bun "$fakebin" "$marker"
    run_trial_case rt_write_fail "$work" "$fakebin"
    assert_stdout_has_line "a failing jq write makes run_trial return non-zero" rt_write_fail DIED
    assert_true "bun does not start after a failing host-stats jq write" test ! -e "$marker"

    # Control: nothing fails, so the fake bun runs and run_trial returns 0. This
    # also proves the marker harness works and that case 2 fails because of the
    # directory, not the probe stubs.
    root="$(new_root rt_ok)"
    work="$root/work"
    fakebin="$root/bin"
    marker="$root/bun-ran"
    mkdir -p "$work"
    make_marker_bun "$fakebin" "$marker"
    run_trial_case rt_ok "$work" "$fakebin"
    assert_exit "control: run_trial with every step succeeding exits 0" rt_ok 0
    assert_stdout_lacks_line "control: run_trial does not return non-zero" rt_ok DIED
    assert_true "control: bun starts when every step succeeds" test -e "$marker"
    assert_true "control: the host-stats fixture was written" test -s "$work/host-stats-1.json"
}

# make_main_fixture <root>: a castor repo (with a stub stage-scenarios) and an
# evals repo, both seeded, plus an empty runs root, under <root>.
make_main_fixture() {
    make_seed_repo "$1/castor"
    make_seed_repo "$1/evals"
    mkdir -p "$1/castor/scripts/evals" "$1/runs"
    printf '#!/bin/sh\nexit 0\n' >"$1/castor/scripts/evals/stage-scenarios"
    chmod +x "$1/castor/scripts/evals/stage-scenarios"
}

# run_main_trial_fails <name> <root> [mutation]: drives main with every
# external step stubbed (preflight, prepare_runs_root, run_trial), so nothing
# touches /Users/Shared or starts a paid run. The stub run_trial copies meta.json
# aside (the state main wrote before any trial), runs <mutation> (a shell
# snippet, default no-op) against the castor repo, then fails. main then takes
# its `run_trial || { check_drift; die }` path.
run_main_trial_fails() {
    run_in_sourced "$1" \
        'FIXTURE="$2"; MUTATION="$3"
CASTOR_ROOT="$FIXTURE/castor"; EVALS_DIR="$FIXTURE/evals"; RUNS_ROOT="$FIXTURE/runs"
preflight() { :; }
prepare_runs_root() { :; }
run_trial() { cp "$WORK/meta.json" "$FIXTURE/meta.before"; eval "$MUTATION"; return 1; }
main' \
        "$2" "${3:-:}"
}

# work_dir_of <root>: prints the one work dir main created under <root>/runs.
work_dir_of() {
    find "$1/runs" -mindepth 1 -maxdepth 1 -type d | head -n 1
}

# main, P2: a trial that fails after HEAD moved must still stamp the baseline
# dirty, warn, and then die with the existing message. Why: the die message
# sends the human to summarize the finished trials by hand, and that summary
# reads meta.json, so it must say dirty when castor changed under the trials.
test_main_trial_failure_after_head_moved_marks_dirty_warns_then_dies() {
    local root work warn_line die_line
    root="$(new_root main_fail_moved)"
    make_main_fixture "$root"

    run_main_trial_fails main_fail_moved "$root" \
        'git -C "$CASTOR_ROOT" commit --allow-empty -q -m moved'
    work="$(work_dir_of "$root")"
    assert_exit "a failed trial still exits 1" main_fail_moved 1
    assert_true "a work dir was created, so the failure path was reached" test -n "$work"
    assert_true "the run started clean (castor_dirty false before the trial)" \
        test "$(jq -r '.castor_dirty' "$root/meta.before")" = false
    assert_true "meta.json castor_dirty becomes true after the failed trial" \
        test "$(meta_castor_dirty "$work")" = true
    assert_stderr_contains "the drift warning is printed" main_fail_moved \
        "warning: castor changed during the run"
    assert_stderr_contains "the existing die message is kept" main_fail_moved \
        "error: trial 1 failed (work dir: $work); summarize finished trials with scripts/evals/summarize-baseline $work"

    warn_line="$(grep -Fn -- "warning: castor changed during the run" "$OUT_DIR/main_fail_moved.err" | head -n 1 | cut -d: -f1)" || true
    die_line="$(grep -Fn -- "error: trial 1 failed" "$OUT_DIR/main_fail_moved.err" | head -n 1 | cut -d: -f1)" || true
    assert_true "the drift warning comes before the die message" \
        test -n "$warn_line" -a -n "$die_line" -a "${warn_line:-0}" -lt "${die_line:-0}"
}

# main, P2: when HEAD did not move and the tree is clean, the failure path
# leaves meta.json alone and prints no drift warning. Why: a warning on every
# failed trial would claim a change that did not happen. This passes on the
# script as it was before P2 and stops an implementation that always marks dirty.
test_main_trial_failure_unchanged_head_leaves_meta_alone() {
    local root work
    root="$(new_root main_fail_same)"
    make_main_fixture "$root"

    run_main_trial_fails main_fail_same "$root"
    work="$(work_dir_of "$root")"
    assert_exit "a failed trial with no drift exits 1" main_fail_same 1
    assert_true "a work dir was created, so the failure path was reached" test -n "$work"
    assert_true "meta.json is byte-identical to what main wrote before the trial" \
        cmp -s "$root/meta.before" "$work/meta.json"
    assert_true "meta.json castor_dirty stays false" test "$(meta_castor_dirty "$work")" = false
    assert_stderr_not_contains "no drift warning is printed" main_fail_same "warning"
    assert_stderr_contains "the die message is as today" main_fail_same \
        "error: trial 1 failed (work dir: $work); summarize finished trials with scripts/evals/summarize-baseline $work"
}

# run_need_number <name> <metric> <value> [decimal]
run_need_number() {
    run_in_sourced "$1" 'need_number "$2" "$3" "${4:-}"' "$2" "$3" "${4:-}"
}

# need_number: integers pass, decimals pass only with the decimal flag, empty
# and text die naming the metric. Why: jq --argjson "" exits 2, which reads as
# a usage error and leaves an empty host-stats fixture behind.
test_need_number_integer_decimal_empty_text() {
    run_need_number nn_int pid_max 5
    assert_exit "integer 5 is accepted" nn_int 0

    run_need_number nn_dec load1 1.5 decimal
    assert_exit "1.5 is accepted with the decimal flag" nn_dec 0

    run_need_number nn_dec_plain page_size 1.5
    assert_exit "1.5 without the decimal flag dies" nn_dec_plain 1
    assert_stderr_contains "the die names the metric" nn_dec_plain "page_size"

    run_need_number nn_empty mem_total_bytes ''
    assert_exit "an empty value dies" nn_empty 1
    assert_stderr_contains "the die names the metric for an empty value" nn_empty "mem_total_bytes"

    run_need_number nn_text process_count x
    assert_exit "a text value dies" nn_text 1
    assert_stderr_contains "the die names the metric for a text value" nn_text "process_count"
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
test_check_drift_head_moved_marks_dirty_and_warns
test_check_drift_clean_to_dirty_warns
test_check_drift_dirty_at_start_and_end_no_warning
test_check_drift_warning_names_shared
test_write_baseline_summarize_failure_leaves_no_tmp
test_refuse_existing_baseline_existing_file_dies
test_oauth_token_configured_placeholder_fails
test_oauth_token_configured_env_file_token_passes
test_oauth_token_configured_env_overrides_file
test_oauth_token_configured_env_local_only_passes
test_oauth_token_configured_env_local_wins_over_env
test_oauth_token_configured_env_local_without_key_falls_through
test_oauth_token_configured_length_floor_is_50_characters
test_oauth_token_configured_exported_token_beats_stub_files
test_preflight_short_token_die_names_sources_and_rules
test_claude_responds_hung_claude_fails
test_preflight_claude_failure_wording_matches_cause
test_run_trial_host_stats_failure_does_not_start_bun
test_main_trial_failure_after_head_moved_marks_dirty_warns_then_dies
test_main_trial_failure_unchanged_head_leaves_meta_alone
test_need_number_integer_decimal_empty_text

if [[ "$FAILURES" -gt 0 ]]; then
    echo "STATUS: FAILED ($FAILURES failure(s))"
    exit 1
fi

echo "STATUS: PASSED"
