#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SCRIPT_UNDER_TEST="${SCRIPT_UNDER_TEST:-$REPO_ROOT/scripts/evals/stage-scenarios}"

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

# make_src <case-name>: create an empty source scenarios dir, print its path.
make_src() {
    local src="$TEST_ROOT/$1/src"
    mkdir -p "$src"
    printf '%s\n' "$src"
}

# run_stage <args...>: run the script under test, capturing its exit code in
# STAGE_RC and its combined output in STAGE_OUT. Never aborts the test run.
run_stage() {
    STAGE_RC=0
    STAGE_OUT="$("$SCRIPT_UNDER_TEST" "$@" 2>&1)" || STAGE_RC=$?
}

# assert_file_equals <description> <file> <expected-content>
# Compares exact bytes; a missing file fails (so a no-op script cannot pass).
assert_file_equals() {
    local description="$1"
    local file="$2"
    local expected="$3"

    if [[ ! -f "$file" ]]; then
        fail "$description"
        echo "    missing file: $file"
        return
    fi

    if printf '%s' "$expected" | cmp -s - "$file"; then
        pass "$description"
    else
        fail "$description"
        echo "    expected:"
        printf '%s' "$expected" | sed 's/^/      /'
        echo "    actual:"
        sed 's/^/      /' "$file"
    fi
}

# assert_staged_unchanged <description> <src-file> <dst-file>
# The dst copy must exist and be byte-identical to the source.
assert_staged_unchanged() {
    local description="$1"
    local src_file="$2"
    local dst_file="$3"

    if [[ ! -f "$dst_file" ]]; then
        fail "$description"
        echo "    missing file: $dst_file"
        return
    fi

    if cmp -s "$src_file" "$dst_file"; then
        pass "$description"
    else
        fail "$description"
        echo "    $dst_file differs from $src_file"
    fi
}

assert_exit() {
    local description="$1"
    local expected="$2"

    if [[ "$STAGE_RC" -eq "$expected" ]]; then
        pass "$description"
    else
        fail "$description"
        echo "    expected exit $expected, got $STAGE_RC"
        printf '%s\n' "$STAGE_OUT" | sed 's/^/      /'
    fi
}

echo "stage-scenarios tests"

# 1. checks.sh: superpowers:<skill> becomes castor:<skill>.
src="$(make_src rewrite-checks)"
dst="$TEST_ROOT/rewrite-checks/dst"
mkdir -p "$src/scen"
printf 'check-transcript skill-called superpowers:writing-plans\n' > "$src/scen/checks.sh"
run_stage "$src" "$dst"
assert_file_equals \
    "checks.sh: superpowers:writing-plans is rewritten to castor:writing-plans" \
    "$dst/scen/checks.sh" \
    $'check-transcript skill-called castor:writing-plans\n'

# 2. Several references on one line are all rewritten (the g flag).
src="$(make_src rewrite-two-per-line)"
dst="$TEST_ROOT/rewrite-two-per-line/dst"
mkdir -p "$src/scen"
printf 'check-transcript skill-order superpowers:brainstorming superpowers:test-driven-development\n' \
    > "$src/scen/checks.sh"
run_stage "$src" "$dst"
assert_file_equals \
    "checks.sh: two references on one line are both rewritten" \
    "$dst/scen/checks.sh" \
    $'check-transcript skill-order castor:brainstorming castor:test-driven-development\n'

# 3. story.md is rewritten too.
src="$(make_src rewrite-story)"
dst="$TEST_ROOT/rewrite-story/dst"
mkdir -p "$src/scen"
printf 'The agent is told to start by naming `superpowers:brainstorming`.\n' > "$src/scen/story.md"
run_stage "$src" "$dst"
assert_file_equals \
    "story.md: superpowers:brainstorming is rewritten to castor:brainstorming" \
    "$dst/scen/story.md" \
    $'The agent is told to start by naming `castor:brainstorming`.\n'

# 4. checks-manifest.json is rewritten too.
src="$(make_src rewrite-manifest)"
dst="$TEST_ROOT/rewrite-manifest/dst"
mkdir -p "$src/scen"
printf '{"check": "skill-called", "args": ["superpowers:writing-plans"]}\n' \
    > "$src/scen/checks-manifest.json"
run_stage "$src" "$dst"
assert_file_equals \
    "checks-manifest.json: args entry is rewritten to castor:writing-plans" \
    "$dst/scen/checks-manifest.json" \
    $'{"check": "skill-called", "args": ["castor:writing-plans"]}\n'

# 5. Paths that merely contain "superpowers" are not skill references.
src="$(make_src paths-unchanged)"
dst="$TEST_ROOT/paths-unchanged/dst"
mkdir -p "$src/scen"
printf 'Spec at docs/superpowers/specs/x.md\nProgress in .superpowers/sdd/progress.md\n' \
    > "$src/scen/story.md"
run_stage "$src" "$dst"
assert_staged_unchanged \
    "story.md: docs/superpowers/... and .superpowers/... paths are left unchanged" \
    "$src/scen/story.md" "$dst/scen/story.md"

# 6. "superpowers-bootstrap" and the "superpowers:<name>" placeholder are not
# skill references (the placeholder has no [a-z0-9] after the colon).
src="$(make_src placeholder-unchanged)"
dst="$TEST_ROOT/placeholder-unchanged/dst"
mkdir -p "$src/scen"
printf 'Run superpowers-bootstrap first.\nSkills are written superpowers:<name> upstream.\n' \
    > "$src/scen/story.md"
run_stage "$src" "$dst"
assert_staged_unchanged \
    "story.md: superpowers-bootstrap and superpowers:<name> are left unchanged" \
    "$src/scen/story.md" "$dst/scen/story.md"

# 7. Only checks.sh, checks-manifest.json and story.md are rewritten; setup
# scripts and fixtures keep upstream names byte for byte.
src="$(make_src other-files-unchanged)"
dst="$TEST_ROOT/other-files-unchanged/dst"
mkdir -p "$src/scen/fixtures"
printf 'echo superpowers:executing-plans\n' > "$src/scen/setup.sh"
printf '# Plan\nUse superpowers:executing-plans to run this.\n' > "$src/scen/fixtures/plan.md"
run_stage "$src" "$dst"
assert_staged_unchanged \
    "setup.sh: superpowers:executing-plans is left byte-identical" \
    "$src/scen/setup.sh" "$dst/scen/setup.sh"
assert_staged_unchanged \
    "fixtures/plan.md: superpowers:executing-plans is left byte-identical" \
    "$src/scen/fixtures/plan.md" "$dst/scen/fixtures/plan.md"

# 8. The source tree is never modified, and the rewrite happened in dst.
src="$(make_src source-untouched)"
dst="$TEST_ROOT/source-untouched/dst"
before="$TEST_ROOT/source-untouched/before"
mkdir -p "$src/scen"
printf 'check-transcript skill-called superpowers:writing-plans\n' > "$src/scen/checks.sh"
printf 'naming `superpowers:brainstorming`\n' > "$src/scen/story.md"
printf '{"args": ["superpowers:writing-plans"]}\n' > "$src/scen/checks-manifest.json"
cp -R "$src" "$before"
run_stage "$src" "$dst"
if [[ -f "$dst/scen/checks.sh" ]] && grep -q 'castor:writing-plans' "$dst/scen/checks.sh" \
    && diff -r "$before" "$src" > /dev/null; then
    pass "source tree is identical to its pre-run copy and dst holds the rewrite"
else
    fail "source tree is identical to its pre-run copy and dst holds the rewrite"
fi

# 9. Missing source dir exits 1.
dst="$TEST_ROOT/missing-src/dst"
mkdir -p "$TEST_ROOT/missing-src"
run_stage "$TEST_ROOT/missing-src/does-not-exist" "$dst"
assert_exit "missing source dir exits 1" 1

# 10. Wrong argument count exits 2.
src="$(make_src one-arg)"
run_stage "$src"
assert_exit "one argument exits 2" 2

# --- staging counts and leftover warnings (pr2 review fixes, Task 5.2) ------
# Why: staging zero files silently ran trials with no checks, and a reference
# the regex cannot rewrite (uppercase, say) silently kept an upstream skill
# name in a check that can then never pass.

# run_stage_split <args...>: like run_stage, but stdout and stderr are kept
# apart (STAGE_OUT, STAGE_ERR) so the tests can assert on stderr alone.
run_stage_split() {
    STAGE_RC=0
    STAGE_OUT="$("$SCRIPT_UNDER_TEST" "$@" 2>"$TEST_ROOT/split.err")" || STAGE_RC=$?
    STAGE_ERR="$(cat "$TEST_ROOT/split.err")"
}

# assert_err_has_line <description> <fixed text>: some stderr line contains it.
assert_err_has_line() {
    local description="$1"
    local text="$2"

    if printf '%s\n' "$STAGE_ERR" | grep -qF -- "$text"; then
        pass "$description"
    else
        fail "$description"
        echo "    expected stderr to contain: $text"
        printf '%s\n' "$STAGE_ERR" | sed 's/^/      stderr: /'
    fi
}

# assert_err_lacks <description> <fixed text>
assert_err_lacks() {
    local description="$1"
    local text="$2"

    if printf '%s\n' "$STAGE_ERR" | grep -qF -- "$text"; then
        fail "$description"
        printf '%s\n' "$STAGE_ERR" | sed 's/^/      stderr: /'
    else
        pass "$description"
    fi
}

test_stage_scenarios_no_matching_files_exits_1() {
    local src dst expected

    # A scenario dir holding only files the script never rewrites.
    src="$(make_src no-match)"
    dst="$TEST_ROOT/no-match/dst"
    mkdir -p "$src/scen"
    printf 'echo hello\n' > "$src/scen/setup.sh"
    expected="error: no checks.sh, checks-manifest.json or story.md under $dst/*/"
    run_stage_split "$src" "$dst"
    if [[ "$STAGE_RC" -eq 1 ]]; then
        pass "no matching files: exits 1"
    else
        fail "no matching files: exits 1"
        echo "    expected exit 1, got $STAGE_RC"
    fi
    if [[ "$STAGE_ERR" == "$expected" ]]; then
        pass "no matching files: stderr is the error naming the dst glob"
    else
        fail "no matching files: stderr is the error naming the dst glob"
        echo "    expected: $expected"
        printf '%s\n' "$STAGE_ERR" | sed 's/^/      stderr: /'
    fi

    # An empty source dir stages nothing either.
    src="$(make_src no-match-empty)"
    dst="$TEST_ROOT/no-match-empty/dst"
    expected="error: no checks.sh, checks-manifest.json or story.md under $dst/*/"
    run_stage_split "$src" "$dst"
    if [[ "$STAGE_RC" -eq 1 && "$STAGE_ERR" == "$expected" ]]; then
        pass "no matching files: an empty source dir exits 1 with the same error"
    else
        fail "no matching files: an empty source dir exits 1 with the same error"
        echo "    exit $STAGE_RC"
        printf '%s\n' "$STAGE_ERR" | sed 's/^/      stderr: /'
    fi
}

# Uppercase after the colon is not matched by the rewrite regex, so the
# reference survives into dst and must be reported by file.
test_stage_scenarios_leftover_superpowers_warns() {
    local src dst

    src="$(make_src leftover)"
    dst="$TEST_ROOT/leftover/dst"
    mkdir -p "$src/scen1" "$src/scen2" "$src/scen3"
    printf 'check-transcript skill-called superpowers:Foo\n' > "$src/scen1/checks.sh"
    printf 'naming `superpowers:Bar`\n' > "$src/scen2/story.md"
    printf 'check-transcript skill-called superpowers:writing-plans\n' > "$src/scen3/checks.sh"
    run_stage_split "$src" "$dst"

    # Why: a leftover is a warning, never a failure; run-baseline must not die after staging.
    assert_exit "leftover superpowers: staging still exits 0" 0
    assert_err_has_line "leftover superpowers: warning names scen1/checks.sh" "$dst/scen1/checks.sh"
    assert_err_has_line "leftover superpowers: warning names scen2/story.md" "$dst/scen2/story.md"
    assert_err_lacks "leftover superpowers: no warning for the fully rewritten scen3/checks.sh" "$dst/scen3/checks.sh"
    assert_file_equals \
        "leftover superpowers: the rewritable reference in scen3 is still rewritten" \
        "$dst/scen3/checks.sh" \
        $'check-transcript skill-called castor:writing-plans\n'
    assert_staged_unchanged \
        "leftover superpowers: the unmatched reference is left as it was" \
        "$src/scen1/checks.sh" "$dst/scen1/checks.sh"
}

# checks-manifest.json is one of the three files the leftover scan covers. Why:
# dropping its glob from the scan passed every test, so a manifest check naming
# an upstream skill could never pass and nothing said so.
test_stage_scenarios_leftover_in_manifest_json_warns() {
    local src dst

    src="$(make_src leftover-manifest)"
    dst="$TEST_ROOT/leftover-manifest/dst"
    mkdir -p "$src/scen1" "$src/scen2"
    printf '{"check": "skill-called", "args": ["superpowers:Foo"]}\n' > "$src/scen1/checks-manifest.json"
    printf '{"check": "skill-called", "args": ["superpowers:writing-plans"]}\n' > "$src/scen2/checks-manifest.json"
    run_stage_split "$src" "$dst"

    assert_exit "leftover in manifest: staging still exits 0" 0
    assert_err_has_line "leftover in manifest: warning names scen1/checks-manifest.json" "$dst/scen1/checks-manifest.json"
    assert_err_lacks "leftover in manifest: no warning for the fully rewritten scen2/checks-manifest.json" "$dst/scen2/checks-manifest.json"
    assert_file_equals \
        "leftover in manifest: the rewritable reference in scen2 is still rewritten" \
        "$dst/scen2/checks-manifest.json" \
        $'{"check": "skill-called", "args": ["castor:writing-plans"]}\n'
}

# Guards against over-warning: a normal staging run is silent.
test_stage_scenarios_clean_rewrite_emits_no_warning() {
    local src dst

    src="$(make_src clean)"
    dst="$TEST_ROOT/clean/dst"
    mkdir -p "$src/scen"
    printf 'check-transcript skill-called superpowers:writing-plans\n' > "$src/scen/checks.sh"
    run_stage_split "$src" "$dst"

    if [[ "$STAGE_RC" -eq 0 && -z "$STAGE_ERR" && -z "$STAGE_OUT" ]]; then
        pass "clean rewrite: exits 0 with no output"
    else
        fail "clean rewrite: exits 0 with no output"
        echo "    exit $STAGE_RC"
        printf '%s\n' "$STAGE_ERR" | sed 's/^/      stderr: /'
        printf '%s\n' "$STAGE_OUT" | sed 's/^/      stdout: /'
    fi
}

# --- using-superpowers is renamed to using-castor (R3, Task 1.3) ---------------
# Why: skills/using-superpowers becomes skills/using-castor, so a scenario that
# tells the agent to load superpowers:using-superpowers would otherwise be
# staged against a skill that does not exist.

# assert_quiet_run <description>: the last run_stage_split exited 0 with no
# stdout and no stderr (no leftover-superpowers warning for rewritten text).
assert_quiet_run() {
    local description="$1"

    if [[ "$STAGE_RC" -eq 0 && -z "$STAGE_ERR" && -z "$STAGE_OUT" ]]; then
        pass "$description"
    else
        fail "$description"
        echo "    exit $STAGE_RC"
        printf '%s\n' "$STAGE_ERR" | sed 's/^/      stderr: /'
        printf '%s\n' "$STAGE_OUT" | sed 's/^/      stdout: /'
    fi
}

# assert_src_unmodified <description> <before-copy> <src>
assert_src_unmodified() {
    local description="$1"
    local before="$2"
    local src="$3"

    if diff -r "$before" "$src" > /dev/null; then
        pass "$description"
    else
        fail "$description"
        diff -r "$before" "$src" | sed 's/^/      /'
    fi
}

# Prefixed name: the bare rule runs first (superpowers:using-superpowers ->
# superpowers:using-castor), then the generic rule gives castor:using-castor.
# Other skills on the same line still take the generic rule only.
test_stage_scenarios_prefixed_using_superpowers_becomes_castor_using_castor() {
    local src dst before

    src="$(make_src using-prefixed)"
    dst="$TEST_ROOT/using-prefixed/dst"
    before="$TEST_ROOT/using-prefixed/before"
    mkdir -p "$src/scen"
    printf 'Load `superpowers:using-superpowers` first, then `superpowers:brainstorming`.\n' \
        > "$src/scen/story.md"
    cp -R "$src" "$before"
    run_stage_split "$src" "$dst"

    assert_file_equals \
        "using-superpowers: story.md superpowers:using-superpowers becomes castor:using-castor, other skills take the generic rewrite" \
        "$dst/scen/story.md" \
        $'Load `castor:using-castor` first, then `castor:brainstorming`.\n'
    assert_quiet_run "using-superpowers: a fully rewritten story.md stages with no output"
    assert_src_unmodified "using-superpowers: the source tree is left untouched" "$before" "$src"
}

# Bare words (the scenario's grading criteria) are rewritten without a prefix.
test_stage_scenarios_bare_using_superpowers_words_become_using_castor() {
    local src dst before

    src="$(make_src using-bare)"
    dst="$TEST_ROOT/using-bare/dst"
    before="$TEST_ROOT/using-bare/before"
    mkdir -p "$src/scen"
    printf 'under the using-superpowers references/ directory (e.g. codex-tools.md)\nusing-superpowers'"'"' Platform Adaptation section\n' \
        > "$src/scen/story.md"
    cp -R "$src" "$before"
    run_stage_split "$src" "$dst"

    assert_file_equals \
        "using-superpowers: bare words 'references/' and ''Platform' become using-castor" \
        "$dst/scen/story.md" \
        $'under the using-castor references/ directory (e.g. codex-tools.md)\nusing-castor\' Platform Adaptation section\n'
    assert_quiet_run "using-superpowers: rewritten bare words stage with no output"
    assert_src_unmodified "using-superpowers: the source tree is left untouched for bare words" "$before" "$src"
}

# Control for the lookarounds (?<![a-z0-9-]) and (?![a-z0-9-]): a longer skill
# name that merely starts with using-superpowers belongs to the generic rule.
# \b would rewrite it to using-castor-extra, because - is a non-word character.
# This passes before the change too (nothing rewrites using-superpowers yet);
# it guards the implementation against a \b regression.
test_stage_scenarios_using_superpowers_extra_twin_takes_generic_rule() {
    local src dst before

    src="$(make_src using-twin)"
    dst="$TEST_ROOT/using-twin/dst"
    before="$TEST_ROOT/using-twin/before"
    mkdir -p "$src/scen"
    printf 'Load superpowers:using-superpowers-extra now.\n' > "$src/scen/story.md"
    cp -R "$src" "$before"
    run_stage_split "$src" "$dst"

    assert_file_equals \
        "using-superpowers: the -extra twin becomes castor:using-superpowers-extra, not castor:using-castor-extra" \
        "$dst/scen/story.md" \
        $'Load castor:using-superpowers-extra now.\n'
    assert_quiet_run "using-superpowers: the -extra twin stages with no output"
    assert_src_unmodified "using-superpowers: the source tree is left untouched for the twin" "$before" "$src"
}

# Control for the leading lookbehind (?<![a-z0-9-]): a longer name that merely
# ends in using-superpowers is not the old skill name, and with no superpowers:
# prefix the generic rule leaves it alone, so it must come through unchanged.
# Without the lookbehind the bare rule would rewrite it to pre-using-castor.
# This passes today; it guards against a later edit that drops or loosens it.
test_stage_scenarios_name_ending_in_using_superpowers_is_left_unchanged() {
    local src dst before

    src="$(make_src using-lookbehind)"
    dst="$TEST_ROOT/using-lookbehind/dst"
    before="$TEST_ROOT/using-lookbehind/before"
    mkdir -p "$src/scen"
    printf 'a pre-using-superpowers x\nx-using-superpowers\nabusing-superpowers\n' \
        > "$src/scen/story.md"
    cp -R "$src" "$before"
    run_stage_split "$src" "$dst"

    assert_staged_unchanged \
        "using-superpowers: names ending in using-superpowers (pre-, x-, ab prefix) are left unchanged" \
        "$src/scen/story.md" "$dst/scen/story.md"
    assert_quiet_run "using-superpowers: the lookbehind twin stages with no output"
    assert_src_unmodified "using-superpowers: the source tree is left untouched for the lookbehind twin" "$before" "$src"
}

# A scenario whose post() names docs/superpowers checks where castor writes, and
# castor writes to docs/castor. Why: left alone, such a scenario fails (or, when
# the check is negated, passes without testing anything) after the rename.
test_stage_scenarios_output_path_in_post_becomes_docs_castor() {
    local src dst
    src="$(make_src output-path-post)"
    dst="$TEST_ROOT/output-path-post/dst"
    mkdir -p "$src/scen"
    printf "pre() {\n    not file-exists 'docs/superpowers'\n}\n\npost() {\n    file-exists 'docs/superpowers/plans/*.md'\n}\n" \
        > "$src/scen/checks.sh"
    printf '{"args":["docs/superpowers/plans/*.md"]}\n' > "$src/scen/checks-manifest.json"
    printf 'A plan exists under docs/superpowers/plans/.\n' > "$src/scen/story.md"
    run_stage "$src" "$dst"
    assert_file_equals "output path: checks.sh is retargeted in pre() and post()" "$dst/scen/checks.sh" \
        $'pre() {\n    not file-exists \'docs/castor\'\n}\n\npost() {\n    file-exists \'docs/castor/plans/*.md\'\n}\n'
    assert_file_equals "output path: checks-manifest.json is retargeted" "$dst/scen/checks-manifest.json" \
        $'{"args":["docs/castor/plans/*.md"]}\n'
    assert_file_equals "output path: story.md is retargeted" "$dst/scen/story.md" \
        $'A plan exists under docs/castor/plans/.\n'
}

# A scenario that plants docs/superpowers files keeps the path. Why: its setup
# helpers still create the old folder, and castor must still find files there.
test_stage_scenarios_planted_path_in_pre_only_is_left_unchanged() {
    local src dst
    src="$(make_src planted-path-pre)"
    dst="$TEST_ROOT/planted-path-pre/dst"
    mkdir -p "$src/scen"
    printf "pre() {\n    file-exists 'docs/superpowers/plans/a.md'\n}\n\npost() {\n    git-repo\n}\n" \
        > "$src/scen/checks.sh"
    printf 'You have a plan at docs/superpowers/plans/a.md.\n' > "$src/scen/story.md"
    run_stage "$src" "$dst"
    assert_staged_unchanged "planted path: checks.sh is left unchanged" "$src/scen/checks.sh" "$dst/scen/checks.sh"
    assert_staged_unchanged "planted path: story.md is left unchanged" "$src/scen/story.md" "$dst/scen/story.md"
}

test_stage_scenarios_no_matching_files_exits_1
test_stage_scenarios_prefixed_using_superpowers_becomes_castor_using_castor
test_stage_scenarios_name_ending_in_using_superpowers_is_left_unchanged
test_stage_scenarios_bare_using_superpowers_words_become_using_castor
test_stage_scenarios_using_superpowers_extra_twin_takes_generic_rule
test_stage_scenarios_leftover_superpowers_warns
test_stage_scenarios_leftover_in_manifest_json_warns
test_stage_scenarios_clean_rewrite_emits_no_warning
test_stage_scenarios_output_path_in_post_becomes_docs_castor
test_stage_scenarios_planted_path_in_pre_only_is_left_unchanged

if [[ "$FAILURES" -gt 0 ]]; then
    echo "STATUS: FAILED ($FAILURES failure(s))"
    exit 1
fi

echo "STATUS: PASSED"
