#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# SCRIPT_UNDER_TEST lets the reconcile step point this at /usr/bin/true to
# prove the tests can fail.
SCRIPT_UNDER_TEST="${SCRIPT_UNDER_TEST:-$REPO_ROOT/scripts/evals/summarize-baseline}"

CASTOR_REV="abcdef1234567890abcdef1234567890abcdef12"
EVALS_REV="1234567890abcdef1234567890abcdef12345678"

FAILURES=0
TEST_ROOT="$(mktemp -d)"

cleanup() {
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

pass() {
    echo "  [PASS] $1"
}

fail() {
    echo "  [FAIL] $1"
    FAILURES=$((FAILURES + 1))
}

# write_meta <work> <dirty: true|false> <scenarios json: null|"csv"> <trials>
write_meta() {
    local work="$1"
    local dirty="$2"
    local scenarios="$3"
    local trials="$4"

    mkdir -p "$work"
    printf '{"date":"2026-11-08","castor_rev":"%s","castor_dirty":%s,"evals_rev":"%s","coding_agent":"claude","credential":"opus5_sub","tier":"sentinel","trials":%s,"scenarios":%s}\n' \
        "$CASTOR_REV" "$dirty" "$EVALS_REV" "$trials" "$scenarios" >"$work/meta.json"
}

# add_row <work> <trial> <scenario> <run_id|null> [skipped-reason]
# Appends one row to trial-<n>/batches/b<n>/results.jsonl.
add_row() {
    local work="$1"
    local trial="$2"
    local scenario="$3"
    local run_id="$4"
    local skipped="${5:-}"
    local batch_dir="$work/trial-$trial/batches/b$trial"
    local run_json="null"
    local skipped_json=""

    mkdir -p "$batch_dir"
    if [[ "$run_id" != "null" ]]; then
        run_json="\"$run_id\""
    fi
    if [[ -n "$skipped" ]]; then
        skipped_json=",\"skipped\":\"$skipped\""
    fi
    printf '{"scenario":"%s","coding_agent":"claude","credential":"opus5_sub"%s,"run_id":%s}\n' \
        "$scenario" "$skipped_json" "$run_json" >>"$batch_dir/results.jsonl"
}

# add_verdict <work> <trial> <run_id> <raw file content>
add_verdict() {
    local work="$1"
    local trial="$2"
    local run_id="$3"
    local content="$4"

    mkdir -p "$work/trial-$trial/$run_id"
    printf '%s\n' "$content" >"$work/trial-$trial/$run_id/verdict.json"
}

# build_main_fixture <work>: the Task 2 fixture table.
build_main_fixture() {
    local work="$1"

    write_meta "$work" false null 3

    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a '{"final":"pass"}'
    add_row "$work" 1 beta r1b
    add_verdict "$work" 1 r1b '{"final":"fail"}'
    add_row "$work" 1 gamma null
    add_row "$work" 1 delta null directive

    add_row "$work" 2 alpha r2a
    add_verdict "$work" 2 r2a '{"final":"pass"}'
    add_row "$work" 2 beta r2b
    add_verdict "$work" 2 r2b '{"final":"indeterminate"}'
    add_row "$work" 2 gamma r2g
    # no verdict file for r2g
    add_row "$work" 2 delta null tier
}

# write_expected <file> <header line> <table rows...> -- <overall line>
# Builds the frozen markdown layout around the variable parts.
write_expected() {
    local file="$1"
    local header="$2"
    shift 2

    {
        printf '# Castor eval baseline: 2026-11-08\n\n'
        printf '%s\n\n' "$header"
        printf '| Scenario | Pass | Fail | Indeterminate | Pass rate |\n'
        printf '|---|---|---|---|---|\n'
        while [[ "$#" -gt 1 ]]; do
            printf '%s\n' "$1"
            shift
        done
        printf '\n%s\n' "$1"
    } >"$file"
}

# run_script <name> [args...]: captures stdout, stderr and the exit code in
# $TEST_ROOT/<name>.{out,err,rc}.
run_script() {
    local name="$1"
    shift
    local rc=0

    "$SCRIPT_UNDER_TEST" "$@" >"$TEST_ROOT/$name.out" 2>"$TEST_ROOT/$name.err" || rc=$?
    printf '%s\n' "$rc" >"$TEST_ROOT/$name.rc"
}

assert_exit() {
    local description="$1"
    local name="$2"
    local expected="$3"
    local actual

    actual="$(cat "$TEST_ROOT/$name.rc")"
    if [[ "$actual" == "$expected" ]]; then
        pass "$description"
    else
        fail "$description"
        echo "    expected exit $expected, got $actual"
        sed 's/^/      stderr: /' "$TEST_ROOT/$name.err"
    fi
}

# assert_stdout_exact <description> <name> <expected file>: byte-exact diff,
# including the single trailing newline.
assert_stdout_exact() {
    local description="$1"
    local name="$2"
    local expected_file="$3"

    if diff "$expected_file" "$TEST_ROOT/$name.out" >"$TEST_ROOT/$name.diff" 2>&1; then
        pass "$description"
    else
        fail "$description"
        sed 's/^/      /' "$TEST_ROOT/$name.diff"
    fi
}

# assert_stderr_exact <description> <name> <expected file>: byte-exact diff of
# everything the script wrote to stderr.
assert_stderr_exact() {
    local description="$1"
    local name="$2"
    local expected_file="$3"

    if diff "$expected_file" "$TEST_ROOT/$name.err" >"$TEST_ROOT/$name.errdiff" 2>&1; then
        pass "$description"
    else
        fail "$description"
        sed 's/^/      /' "$TEST_ROOT/$name.errdiff"
    fi
}

# assert_stderr_empty <description> <name>
assert_stderr_empty() {
    local description="$1"
    local name="$2"

    if [[ ! -s "$TEST_ROOT/$name.err" ]]; then
        pass "$description"
    else
        fail "$description"
        sed 's/^/      stderr: /' "$TEST_ROOT/$name.err"
    fi
}

# warning_line <work> <trial> <run_id>: the frozen warning text for one run.
warning_line() {
    printf 'summarize-baseline: no pass/fail verdict at %s/trial-%s/%s/verdict.json\n' "$1" "$2" "$3"
}

# append_warnings_footer <expected file> <path relative to the work dir>...:
# appends the P1 footer after the **Overall:** line: a blank line,
# **Warnings:**, then one "- no pass/fail verdict at <path>" line per path, in
# the order the runs were read. The bullets follow the heading directly (no
# blank line between): the contract says "**Warnings:**, then - ...", and
# names a blank line everywhere else it wants one.
# Why relative paths: the baseline file is committed, so the footer must not
# carry the local work dir.
append_warnings_footer() {
    local file="$1"
    local path
    shift

    {
        printf '\n**Warnings:**\n'
        for path in "$@"; do
            printf -- '- no pass/fail verdict at %s\n' "$path"
        done
    } >>"$file"
}

# assert_stdout_has_no_warnings <description> <name>: the footer is absent.
assert_stdout_has_no_warnings() {
    local description="$1"
    local name="$2"

    if grep -q 'Warnings' "$TEST_ROOT/$name.out"; then
        fail "$description"
        sed 's/^/      stdout: /' "$TEST_ROOT/$name.out"
    else
        pass "$description"
    fi
}

# assert_stdout_has_no_local_path <description> <name>: the committed file must
# not name the machine that produced it.
assert_stdout_has_no_local_path() {
    local description="$1"
    local name="$2"

    if grep -qF "$TEST_ROOT" "$TEST_ROOT/$name.out"; then
        fail "$description"
        sed 's/^/      stdout: /' "$TEST_ROOT/$name.out"
    else
        pass "$description"
    fi
}

echo "summarize-baseline tests"

# --- main case: Task 2 fixture, exact stdout --------------------------------
# The fixture has one run (trial-2/r2g) with no verdict file, so the footer
# names it. main.nowarn.expected is the same table without the footer; the
# no-warning twin below checks it.
main_work="$TEST_ROOT/main/work"
build_main_fixture "$main_work"
cat >"$TEST_ROOT/main.expected" <<'EOF'
# Castor eval baseline: 2026-11-08

- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 3

| Scenario | Pass | Fail | Indeterminate | Pass rate |
|---|---|---|---|---|
| alpha | 2 | 0 | 0 | 2/2 (100%) |
| beta | 0 | 1 | 1 | 0/1 (0%) |
| gamma | 0 | 0 | 2 | 0/0 (n/a) |

**Overall:** 2/3 determinate runs passed (67%). 3 indeterminate.
EOF
cp "$TEST_ROOT/main.expected" "$TEST_ROOT/main.nowarn.expected"
append_warnings_footer "$TEST_ROOT/main.expected" "trial-2/r2g/verdict.json"
run_script main "$main_work"
assert_exit "main fixture exits 0" main 0
assert_stdout_exact "main fixture stdout matches the frozen markdown exactly" main "$TEST_ROOT/main.expected"

# Skipped rows must not appear as scenarios at all.
if [[ -s "$TEST_ROOT/main.out" ]] && ! grep -q 'delta' "$TEST_ROOT/main.out"; then
    pass "skipped scenario (delta) is omitted from the output"
else
    fail "skipped scenario (delta) is omitted from the output"
fi

# Reading must not modify the work dir.
if [[ -s "$TEST_ROOT/main.out" && ! -e "$main_work/baseline.md" ]]; then
    pass "summarizer prints to stdout and writes nothing into the work dir"
else
    fail "summarizer prints to stdout and writes nothing into the work dir"
fi

# No-warning twin of the main case: the same fixture with the one missing file
# (trial-2/r2g/verdict.json) written as a real "indeterminate" verdict. The
# table is identical, so only the warning differs, and the footer must vanish.
main_twin_work="$TEST_ROOT/main-twin/work"
build_main_fixture "$main_twin_work"
add_verdict "$main_twin_work" 2 r2g '{"final":"indeterminate"}'
run_script main-twin "$main_twin_work"
assert_exit "main twin (r2g verdict present) exits 0" main-twin 0
assert_stderr_empty "main twin (r2g verdict present): nothing on stderr" main-twin
assert_stdout_exact "main twin (r2g verdict present): stdout is the table with no footer" main-twin "$TEST_ROOT/main.nowarn.expected"

# --- a: dirty flag and scenarios filter in the header -----------------------
a_work="$TEST_ROOT/a/work"
build_main_fixture "$a_work"
write_meta "$a_work" true '"alpha,beta"' 3
write_expected "$TEST_ROOT/a.expected" \
    "- castor: abcdef1 (dirty: yes) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 3 · scenarios: alpha,beta" \
    "| alpha | 2 | 0 | 0 | 2/2 (100%) |" \
    "| beta | 0 | 1 | 1 | 0/1 (0%) |" \
    "| gamma | 0 | 0 | 2 | 0/0 (n/a) |" \
    "**Overall:** 2/3 determinate runs passed (67%). 3 indeterminate."
append_warnings_footer "$TEST_ROOT/a.expected" "trial-2/r2g/verdict.json"
run_script a "$a_work"
assert_exit "dirty meta with scenarios exits 0" a 0
assert_stdout_exact "dirty meta prints (dirty: yes) and the scenarios suffix" a "$TEST_ROOT/a.expected"

# --- b: every verdict indeterminate -----------------------------------------
b_work="$TEST_ROOT/b/work"
write_meta "$b_work" false null 1
add_row "$b_work" 1 alpha r1a
add_verdict "$b_work" 1 r1a '{"final":"indeterminate"}'
add_row "$b_work" 1 beta r1b
add_verdict "$b_work" 1 r1b '{"final":"indeterminate"}'
write_expected "$TEST_ROOT/b.expected" \
    "- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 1" \
    "| alpha | 0 | 0 | 1 | 0/0 (n/a) |" \
    "| beta | 0 | 0 | 1 | 0/0 (n/a) |" \
    "**Overall:** 0/0 determinate runs passed (n/a). 2 indeterminate."
run_script b "$b_work"
assert_exit "all-indeterminate fixture exits 0" b 0
assert_stdout_exact "all-indeterminate fixture reports 0/0 (n/a) overall" b "$TEST_ROOT/b.expected"

# --- c: no meta.json --------------------------------------------------------
c_work="$TEST_ROOT/c/work"
add_row "$c_work" 1 alpha r1a
add_verdict "$c_work" 1 r1a '{"final":"pass"}'
run_script c "$c_work"
assert_exit "missing meta.json exits 1" c 1

# --- d: meta present, no results.jsonl --------------------------------------
d_work="$TEST_ROOT/d/work"
write_meta "$d_work" false null 3
run_script d "$d_work"
assert_exit "meta.json without any results.jsonl exits 1" d 1

# --- e: no arguments --------------------------------------------------------
run_script e
assert_exit "no arguments exits 2" e 2

# --- f: unparseable verdict counts as indeterminate -------------------------
f_work="$TEST_ROOT/f/work"
write_meta "$f_work" false null 2
add_row "$f_work" 1 alpha r1a
add_verdict "$f_work" 1 r1a 'not json'
add_row "$f_work" 2 alpha r2a
add_verdict "$f_work" 2 r2a '{"final":"pass"}'
write_expected "$TEST_ROOT/f.expected" \
    "- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 2" \
    "| alpha | 1 | 0 | 1 | 1/1 (100%) |" \
    "**Overall:** 1/1 determinate runs passed (100%). 1 indeterminate."
append_warnings_footer "$TEST_ROOT/f.expected" "trial-1/r1a/verdict.json"
run_script f "$f_work"
assert_exit "verdict file containing 'not json' exits 0" f 0
assert_stdout_exact "verdict file containing 'not json' counts as indeterminate" f "$TEST_ROOT/f.expected"

# --- fix round: only matrix-reason skips are ignored ------------------------
# Why: dropped runs (stopped, rate-limited) and empty tables were silently
# becoming committed baselines.

# g: a "stopped" skip counts as indeterminate for its scenario.
g_work="$TEST_ROOT/g/work"
write_meta "$g_work" false null 1
add_row "$g_work" 1 alpha r1a
add_verdict "$g_work" 1 r1a '{"final":"pass"}'
add_row "$g_work" 1 alpha null stopped
write_expected "$TEST_ROOT/g.expected" \
    "- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 1" \
    "| alpha | 1 | 0 | 1 | 1/1 (100%) |" \
    "**Overall:** 1/1 determinate runs passed (100%). 1 indeterminate."
run_script g "$g_work"
assert_exit "skipped:stopped row exits 0" g 0
assert_stdout_exact "skipped:stopped row counts as indeterminate for alpha" g "$TEST_ROOT/g.expected"

# h: a "rate-limited" skip counts the same way.
h_work="$TEST_ROOT/h/work"
write_meta "$h_work" false null 1
add_row "$h_work" 1 alpha r1a
add_verdict "$h_work" 1 r1a '{"final":"pass"}'
add_row "$h_work" 1 alpha null rate-limited
run_script h "$h_work"
assert_exit "skipped:rate-limited row exits 0" h 0
assert_stdout_exact "skipped:rate-limited row counts as indeterminate for alpha" h "$TEST_ROOT/g.expected"

# i: only matrix-reason skips leaves nothing to count, so exit 1.
i_work="$TEST_ROOT/i/work"
write_meta "$i_work" false null 1
add_row "$i_work" 1 alpha null tier
add_row "$i_work" 1 beta null directive
add_row "$i_work" 1 gamma null draft
add_row "$i_work" 1 delta null harness
add_row "$i_work" 1 epsilon null os
run_script i "$i_work"
assert_exit "only matrix-reason skipped rows (no counted rows) exits 1" i 1

# j: rounding is round-half-up: 1/8 = 12.5% prints 13%, not printf's 12%.
j_work="$TEST_ROOT/j/work"
write_meta "$j_work" false null 1
add_row "$j_work" 1 alpha r1a
add_verdict "$j_work" 1 r1a '{"final":"pass"}'
for n in 1 2 3 4 5 6 7; do
    add_row "$j_work" 1 alpha "f$n"
    add_verdict "$j_work" 1 "f$n" '{"final":"fail"}'
done
write_expected "$TEST_ROOT/j.expected" \
    "- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 1" \
    "| alpha | 1 | 7 | 0 | 1/8 (13%) |" \
    "**Overall:** 1/8 determinate runs passed (13%). 0 indeterminate."
run_script j "$j_work"
assert_exit "1 pass and 7 fails exits 0" j 0
assert_stdout_exact "1 pass and 7 fails rounds half up to 1/8 (13%)" j "$TEST_ROOT/j.expected"

# k: rows are sorted by scenario name (LC_ALL=C), not in file order.
k_work="$TEST_ROOT/k/work"
write_meta "$k_work" false null 1
for s in zeta alpha mid; do
    add_row "$k_work" 1 "$s" "r-$s"
    add_verdict "$k_work" 1 "r-$s" '{"final":"pass"}'
done
write_expected "$TEST_ROOT/k.expected" \
    "- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 1" \
    "| alpha | 1 | 0 | 0 | 1/1 (100%) |" \
    "| mid | 1 | 0 | 0 | 1/1 (100%) |" \
    "| zeta | 1 | 0 | 0 | 1/1 (100%) |" \
    "**Overall:** 3/3 determinate runs passed (100%). 0 indeterminate."
run_script k "$k_work"
assert_exit "unsorted scenarios exit 0" k 0
assert_stdout_exact "scenarios written zeta, alpha, mid print as alpha, mid, zeta" k "$TEST_ROOT/k.expected"

# l: a results.jsonl with a truncated line AFTER a valid counted row is bad
# input. Why the corruption comes last: a truncated first line would also
# exit 1 through the "no counted rows" path, hiding a missing JSON precheck.
# Here, without the precheck, jq prints the alpha row, then fails, and a
# naive reader exits 0 with a partial table.
l_work="$TEST_ROOT/l/work"
write_meta "$l_work" false null 1
add_row "$l_work" 1 alpha r1a
add_verdict "$l_work" 1 r1a '{"final":"pass"}'
printf '{"scenario":"al\n' >>"$l_work/trial-1/batches/b1/results.jsonl"
run_script l "$l_work"
assert_exit "results.jsonl with a truncated JSON line after a valid row exits 1" l 1

# --- verdict warnings (pr2 review fixes, Task 5.2) --------------------------
# Why: summarize-baseline runs after hours of paid trials. A verdict.json that
# is missing or unparseable was silently counted as indeterminate, hiding a
# broken grader. But "indeterminate" is a real grader verdict, and every run
# stays exit 0 so run-baseline does not die after the paid trials.

HEADER_T2="- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 2"
HEADER_T1="- castor: abcdef1 (dirty: no) · evals: 1234567 · agent: claude · credential: opus5_sub · tier: sentinel · trials: 1"

test_summarize_missing_verdict_warns_with_run_path() {
    local work="$TEST_ROOT/missing-verdict/work"

    write_meta "$work" false null 2
    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a '{"final":"pass"}'
    add_row "$work" 1 alpha r1m
    # no verdict file for r1m

    warning_line "$work" 1 r1m >"$TEST_ROOT/missing-verdict.err.expected"
    write_expected "$TEST_ROOT/missing-verdict.out.expected" "$HEADER_T2" \
        "| alpha | 1 | 0 | 1 | 1/1 (100%) |" \
        "**Overall:** 1/1 determinate runs passed (100%). 1 indeterminate."
    append_warnings_footer "$TEST_ROOT/missing-verdict.out.expected" "trial-1/r1m/verdict.json"

    run_script missing-verdict "$work"
    assert_exit "missing verdict: exits 0" missing-verdict 0
    assert_stderr_exact "missing verdict: stderr is exactly one warning naming trial-1/r1m/verdict.json" \
        missing-verdict "$TEST_ROOT/missing-verdict.err.expected"
    assert_stdout_exact "missing verdict: the table, blank line, Overall, blank line, **Warnings:**, then the relative path" \
        missing-verdict "$TEST_ROOT/missing-verdict.out.expected"
    assert_stdout_has_no_local_path "missing verdict: the footer names no absolute path" missing-verdict
}

# No-warning twin of the missing-verdict case: identical except r1m's
# verdict.json exists and says "indeterminate", so the table is unchanged and
# the footer must be gone.
test_summarize_present_verdict_twin_has_no_warnings_footer() {
    local work="$TEST_ROOT/missing-verdict-twin/work"

    write_meta "$work" false null 2
    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a '{"final":"pass"}'
    add_row "$work" 1 alpha r1m
    add_verdict "$work" 1 r1m '{"final":"indeterminate"}'

    write_expected "$TEST_ROOT/missing-verdict-twin.out.expected" "$HEADER_T2" \
        "| alpha | 1 | 0 | 1 | 1/1 (100%) |" \
        "**Overall:** 1/1 determinate runs passed (100%). 1 indeterminate."

    run_script missing-verdict-twin "$work"
    assert_exit "present verdict twin: exits 0" missing-verdict-twin 0
    assert_stderr_empty "present verdict twin: nothing on stderr" missing-verdict-twin
    assert_stdout_has_no_warnings "present verdict twin: no **Warnings:** in stdout" missing-verdict-twin
    assert_stdout_exact "present verdict twin: stdout is the table only, same as the missing-verdict table" \
        missing-verdict-twin "$TEST_ROOT/missing-verdict-twin.out.expected"
}

# Review Focus 4: some rows determinate, some missing a verdict. One warning
# per missing run, still exit 0 with a full table.
test_summarize_mixed_determinate_and_missing_exits_0() {
    local work="$TEST_ROOT/mixed/work"

    write_meta "$work" false null 2
    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a '{"final":"pass"}'
    add_row "$work" 1 gamma r1g
    # no verdict file for r1g
    add_row "$work" 2 beta r2b
    add_verdict "$work" 2 r2b '{"final":"fail"}'
    add_row "$work" 2 gamma r2g
    # no verdict file for r2g

    {
        warning_line "$work" 1 r1g
        warning_line "$work" 2 r2g
    } >"$TEST_ROOT/mixed.err.expected"
    write_expected "$TEST_ROOT/mixed.out.expected" "$HEADER_T2" \
        "| alpha | 1 | 0 | 0 | 1/1 (100%) |" \
        "| beta | 0 | 1 | 0 | 0/1 (0%) |" \
        "| gamma | 0 | 0 | 2 | 0/0 (n/a) |" \
        "**Overall:** 1/2 determinate runs passed (50%). 2 indeterminate."
    append_warnings_footer "$TEST_ROOT/mixed.out.expected" "trial-1/r1g/verdict.json" "trial-2/r2g/verdict.json"

    run_script mixed "$work"
    assert_exit "mixed determinate and missing: exits 0" mixed 0
    assert_stderr_exact "mixed determinate and missing: one warning per missing run, none for determinate runs" \
        mixed "$TEST_ROOT/mixed.err.expected"
    assert_stdout_exact "mixed determinate and missing: footer lists one line per missing run, none for determinate runs" \
        mixed "$TEST_ROOT/mixed.out.expected"
}

# "indeterminate" is a real grader verdict: no warning, and an
# all-indeterminate run must still exit 0 (see case b above).
test_summarize_indeterminate_verdict_does_not_warn() {
    local work="$TEST_ROOT/indeterminate-quiet/work"

    write_meta "$work" false null 1
    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a '{"final":"indeterminate"}'

    write_expected "$TEST_ROOT/indeterminate-quiet.out.expected" "$HEADER_T1" \
        "| alpha | 0 | 0 | 1 | 0/0 (n/a) |" \
        "**Overall:** 0/0 determinate runs passed (n/a). 1 indeterminate."

    run_script indeterminate-quiet "$work"
    assert_exit "indeterminate verdict: exits 0" indeterminate-quiet 0
    assert_stderr_empty "indeterminate verdict: nothing on stderr" indeterminate-quiet
    assert_stdout_exact "indeterminate verdict: counted indeterminate in the table" \
        indeterminate-quiet "$TEST_ROOT/indeterminate-quiet.out.expected"
}

test_summarize_unparseable_verdict_warns() {
    local work="$TEST_ROOT/unparseable/work"

    write_meta "$work" false null 2
    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a 'not json'
    add_row "$work" 2 alpha r2a
    add_verdict "$work" 2 r2a '{"final":"pass"}'

    warning_line "$work" 1 r1a >"$TEST_ROOT/unparseable.err.expected"
    write_expected "$TEST_ROOT/unparseable.out.expected" "$HEADER_T2" \
        "| alpha | 1 | 0 | 1 | 1/1 (100%) |" \
        "**Overall:** 1/1 determinate runs passed (100%). 1 indeterminate."
    append_warnings_footer "$TEST_ROOT/unparseable.out.expected" "trial-1/r1a/verdict.json"

    run_script unparseable "$work"
    assert_exit "unparseable verdict: exits 0" unparseable 0
    assert_stderr_exact "unparseable verdict: stderr is exactly one warning naming trial-1/r1a/verdict.json" \
        unparseable "$TEST_ROOT/unparseable.err.expected"
    assert_stdout_exact "unparseable verdict: the table prints, run counted indeterminate, footer names trial-1/r1a/verdict.json" \
        unparseable "$TEST_ROOT/unparseable.out.expected"
}

# Valid JSON without a string .final is the same broken-grader signal as a
# missing file. jq -r would print "null" or "3" for these, so a naive reader
# that only checks the printed text would swallow them.
test_summarize_verdict_without_string_final_warns() {
    local work="$TEST_ROOT/no-string-final/work"

    write_meta "$work" false null 1
    add_row "$work" 1 alpha r1
    add_verdict "$work" 1 r1 '{}'
    add_row "$work" 1 alpha r2
    add_verdict "$work" 1 r2 '{"final":null}'
    add_row "$work" 1 alpha r3
    add_verdict "$work" 1 r3 '{"final":3}'
    add_row "$work" 1 alpha r4
    add_verdict "$work" 1 r4 ''

    {
        warning_line "$work" 1 r1
        warning_line "$work" 1 r2
        warning_line "$work" 1 r3
        warning_line "$work" 1 r4
    } >"$TEST_ROOT/no-string-final.err.expected"
    write_expected "$TEST_ROOT/no-string-final.out.expected" "$HEADER_T1" \
        "| alpha | 0 | 0 | 4 | 0/0 (n/a) |" \
        "**Overall:** 0/0 determinate runs passed (n/a). 4 indeterminate."
    append_warnings_footer "$TEST_ROOT/no-string-final.out.expected" \
        "trial-1/r1/verdict.json" "trial-1/r2/verdict.json" "trial-1/r3/verdict.json" "trial-1/r4/verdict.json"

    run_script no-string-final "$work"
    assert_exit "verdict without string .final: exits 0" no-string-final 0
    assert_stderr_exact "verdict without string .final: {} / null / number / empty file each warn with their path" \
        no-string-final "$TEST_ROOT/no-string-final.err.expected"
    assert_stdout_exact "verdict without string .final: all four counted indeterminate and listed in the footer" \
        no-string-final "$TEST_ROOT/no-string-final.out.expected"
}

# A row with no run_id never started a run: there is no verdict path to name.
# It stays a silent indeterminate (reported in the table already).
test_summarize_empty_run_id_row_does_not_warn() {
    local work="$TEST_ROOT/empty-run-id/work"

    write_meta "$work" false null 1
    add_row "$work" 1 alpha r1a
    add_verdict "$work" 1 r1a '{"final":"pass"}'
    add_row "$work" 1 gamma null
    add_row "$work" 1 delta null stopped

    write_expected "$TEST_ROOT/empty-run-id.out.expected" "$HEADER_T1" \
        "| alpha | 1 | 0 | 0 | 1/1 (100%) |" \
        "| delta | 0 | 0 | 1 | 0/0 (n/a) |" \
        "| gamma | 0 | 0 | 1 | 0/0 (n/a) |" \
        "**Overall:** 1/1 determinate runs passed (100%). 2 indeterminate."

    run_script empty-run-id "$work"
    assert_exit "empty run_id rows: exits 0" empty-run-id 0
    assert_stderr_empty "empty run_id rows: nothing on stderr" empty-run-id
    assert_stdout_exact "empty run_id rows: counted indeterminate in the table" \
        empty-run-id "$TEST_ROOT/empty-run-id.out.expected"
}

# A string .final outside the grader enum (pass, fail, indeterminate) is the same
# broken-grader signal as a missing file. Why: a grader enum rename or re-case
# (say "PASS") after hours of paid trials was silently folded into
# indeterminate with exit 0. Each case is one run, so each must warn exactly
# once, naming its own verdict path. Matching is exact: no case folding, no
# trimming, and a two-document file must not be read as "fail" or "pass".
test_summarize_unrecognised_final_string_warns() {
    local work="$TEST_ROOT/unrecognised-final/work"

    write_meta "$work" false null 1
    add_row "$work" 1 alpha r1
    add_verdict "$work" 1 r1 '{"final":"PASS"}'
    add_row "$work" 1 alpha r2
    add_verdict "$work" 1 r2 '{"final":"pass "}'
    add_row "$work" 1 alpha r3
    add_verdict "$work" 1 r3 '{"final":""}'
    add_row "$work" 1 alpha r4
    add_verdict "$work" 1 r4 '{"final":"error"}'
    add_row "$work" 1 alpha r5
    add_verdict "$work" 1 r5 '{"final":"fail"}{"final":"pass"}'

    {
        warning_line "$work" 1 r1
        warning_line "$work" 1 r2
        warning_line "$work" 1 r3
        warning_line "$work" 1 r4
        warning_line "$work" 1 r5
    } >"$TEST_ROOT/unrecognised-final.err.expected"
    write_expected "$TEST_ROOT/unrecognised-final.out.expected" "$HEADER_T1" \
        "| alpha | 0 | 0 | 5 | 0/0 (n/a) |" \
        "**Overall:** 0/0 determinate runs passed (n/a). 5 indeterminate."
    append_warnings_footer "$TEST_ROOT/unrecognised-final.out.expected" \
        "trial-1/r1/verdict.json" "trial-1/r2/verdict.json" "trial-1/r3/verdict.json" \
        "trial-1/r4/verdict.json" "trial-1/r5/verdict.json"

    run_script unrecognised-final "$work"
    assert_exit "unrecognised .final string: exits 0" unrecognised-final 0
    assert_stderr_exact "unrecognised .final string: \"PASS\" / \"pass \" / \"\" / \"error\" / two documents each warn once with their path" \
        unrecognised-final "$TEST_ROOT/unrecognised-final.err.expected"
    assert_stdout_exact "unrecognised .final string: the table prints, all five counted indeterminate and listed in the footer" \
        unrecognised-final "$TEST_ROOT/unrecognised-final.out.expected"
}

# Twin pair for one unrecognised .final: "PASS" warns and lands in the footer;
# the only change in the twin is the .final value, a recognised
# "indeterminate", which counts the same cell and prints no footer.
test_summarize_unrecognised_final_twin_has_no_warnings_footer() {
    local warned="$TEST_ROOT/final-pair-warned/work"
    local twin="$TEST_ROOT/final-pair-twin/work"

    write_meta "$warned" false null 1
    add_row "$warned" 1 alpha r1
    add_verdict "$warned" 1 r1 '{"final":"PASS"}'
    write_expected "$TEST_ROOT/final-pair-warned.out.expected" "$HEADER_T1" \
        "| alpha | 0 | 0 | 1 | 0/0 (n/a) |" \
        "**Overall:** 0/0 determinate runs passed (n/a). 1 indeterminate."
    cp "$TEST_ROOT/final-pair-warned.out.expected" "$TEST_ROOT/final-pair-twin.out.expected"
    append_warnings_footer "$TEST_ROOT/final-pair-warned.out.expected" "trial-1/r1/verdict.json"

    write_meta "$twin" false null 1
    add_row "$twin" 1 alpha r1
    add_verdict "$twin" 1 r1 '{"final":"indeterminate"}'

    run_script final-pair-warned "$warned"
    run_script final-pair-twin "$twin"

    assert_exit "unrecognised .final \"PASS\": exits 0" final-pair-warned 0
    assert_stdout_exact "unrecognised .final \"PASS\": footer names trial-1/r1/verdict.json" \
        final-pair-warned "$TEST_ROOT/final-pair-warned.out.expected"
    assert_exit "recognised .final twin: exits 0" final-pair-twin 0
    assert_stderr_empty "recognised .final twin: nothing on stderr" final-pair-twin
    assert_stdout_has_no_warnings "recognised .final twin: no **Warnings:** in stdout" final-pair-twin
    assert_stdout_exact "recognised .final twin: stdout is the table only" \
        final-pair-twin "$TEST_ROOT/final-pair-twin.out.expected"
}

test_summarize_missing_verdict_warns_with_run_path
test_summarize_present_verdict_twin_has_no_warnings_footer
test_summarize_mixed_determinate_and_missing_exits_0
test_summarize_indeterminate_verdict_does_not_warn
test_summarize_unparseable_verdict_warns
test_summarize_verdict_without_string_final_warns
test_summarize_unrecognised_final_string_warns
test_summarize_unrecognised_final_twin_has_no_warnings_footer
test_summarize_empty_run_id_row_does_not_warn

if [[ "$FAILURES" -gt 0 ]]; then
    echo "STATUS: FAILED ($FAILURES failure(s))"
    exit 1
fi

echo "STATUS: PASSED"
