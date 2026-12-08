#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK_UNDER_TEST="$REPO_ROOT/hooks/session-start"
WRAPPER_UNDER_TEST="$REPO_ROOT/hooks/run-hook.cmd"

FAILURES=0
TEST_ROOT="$(mktemp -d)"

cleanup() {
    # The unreadable-skill test leaves a chmod 000 file behind if it aborts, and
    # a guard may block removal. Restore perms and tolerate failure so cleanup
    # never changes the exit status.
    chmod -R u+rwX "$TEST_ROOT" 2>/dev/null || true
    rm -rf "$TEST_ROOT" 2>/dev/null || true
}
trap cleanup EXIT

pass() {
    echo "  [PASS] $1"
}

fail() {
    echo "  [FAIL] $1"
    FAILURES=$((FAILURES + 1))
}

make_home() {
    local name="$1"
    local home="$TEST_ROOT/$name/home"
    mkdir -p "$home"
    printf '%s\n' "$home"
}

assert_command_output() {
    local description="$1"
    local shape="$2"
    local contains="$3"
    local not_contains="$4"
    local home="$5"
    shift 5

    local output
    if ! output="$(env -i PATH="${PATH:-}" HOME="$home" "$@" 2>&1)"; then
        fail "$description"
        echo "    hook exited non-zero"
        echo "$output" | sed 's/^/      /'
        return
    fi

    if printf '%s' "$output" | \
        EXPECT_SHAPE="$shape" \
        EXPECT_CONTAINS="$contains" \
        EXPECT_NOT_CONTAINS="$not_contains" \
        node -e '
const fs = require("fs");

const input = fs.readFileSync(0, "utf8");
let payload;
try {
  payload = JSON.parse(input);
} catch (error) {
  console.error(`invalid JSON: ${error.message}`);
  process.exit(1);
}

function hasOwn(object, key) {
  return Object.prototype.hasOwnProperty.call(object, key);
}

function fail(message) {
  console.error(message);
  process.exit(1);
}

const shape = process.env.EXPECT_SHAPE;
let context;

if (shape === "nested") {
  if (!hasOwn(payload, "hookSpecificOutput")) {
    fail("missing hookSpecificOutput");
  }
  if (hasOwn(payload, "additional_context") || hasOwn(payload, "additionalContext")) {
    fail("nested output also included a top-level context field");
  }
  const hookOutput = payload.hookSpecificOutput;
  if (!hookOutput || typeof hookOutput !== "object" || Array.isArray(hookOutput)) {
    fail("hookSpecificOutput is not an object");
  }
  if (hookOutput.hookEventName !== "SessionStart") {
    fail(`unexpected hookEventName: ${hookOutput.hookEventName}`);
  }
  context = hookOutput.additionalContext;
} else {
  fail(`unknown expected shape: ${shape}`);
}

if (typeof context !== "string" || context.trim() === "") {
  fail("injected context was empty");
}

const expectedText = process.env.EXPECT_CONTAINS || "";
if (expectedText && !context.includes(expectedText)) {
  fail(`context did not contain expected text: ${expectedText}`);
}

const forbiddenTexts = (process.env.EXPECT_NOT_CONTAINS || "")
  .split("\u001f")
  .filter(Boolean);
for (const forbiddenText of forbiddenTexts) {
  if (context.includes(forbiddenText)) {
    fail(`context contained forbidden text: ${forbiddenText}`);
  }
}
'; then
        pass "$description"
    else
        fail "$description"
        echo "    output:"
        echo "$output" | sed 's/^/      /'
    fi
}

echo "SessionStart hook output tests"

# Registration shape: the hook must declare shell:"bash" so Claude Code on
# Windows dispatches via Git Bash (or fails with an actionable error) instead
# of PowerShell/cmd.exe, whose parsers break on the quoted command string
# (PowerShell ParserError; cmd.exe quote-stripping on paths with metacharacters).
if node -e '
const hooks = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const entry = hooks.hooks.SessionStart[0].hooks[0];
if (entry.shell !== "bash") {
  console.error(`SessionStart hook shell is ${JSON.stringify(entry.shell)}, expected "bash"`);
  process.exit(1);
}
if (!/run-hook\.cmd" session-start$/.test(entry.command)) {
  console.error(`unexpected SessionStart command shape: ${entry.command}`);
  process.exit(1);
}
' "$REPO_ROOT/hooks/hooks.json"; then
    pass "hooks.json registers SessionStart with shell:bash dispatch"
else
    fail "hooks.json registers SessionStart with shell:bash dispatch"
fi

claude_home="$(make_home claude-code)"
assert_command_output \
    "Claude Code emits nested SessionStart additionalContext" \
    "nested" \
    "" \
    "" \
    "$claude_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    bash "$HOOK_UNDER_TEST"

# Upstream skill text says superpowers:<name>; the hook must tell the agent
# those references resolve to castor's skills.
alias_home="$(make_home superpowers-alias)"
assert_command_output \
    "SessionStart maps superpowers: skill references to castor:" \
    "nested" \
    $'You have superpowers.\n\nSkill references written as superpowers:<name> mean castor:<name>.' \
    "" \
    "$alias_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    bash "$HOOK_UNDER_TEST"

route_home="$(make_home implement-feature-route)"
assert_command_output \
    "SessionStart routes code changes to castor:implement-feature" \
    "nested" \
    $'Skill references written as superpowers:<name> mean castor:<name>.\n\nBefore any code change (a feature, a fix, or a refactor), invoke castor:implement-feature first. It sizes the task and routes it.' \
    "" \
    "$route_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    bash "$HOOK_UNDER_TEST"

wrapper_home="$(make_home run-hook-wrapper)"
assert_command_output \
    "run-hook.cmd wrapper dispatches to the named session-start script" \
    "nested" \
    "" \
    "" \
    "$wrapper_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    bash "$WRAPPER_UNDER_TEST" session-start

# Other hosts' env vars must not change the shape. Why: castor ships for Claude
# Code only, so the non-Claude output branches were cut (spec §4.11).
cursor_home="$(make_home cursor-env)"
assert_command_output \
    "CURSOR_PLUGIN_ROOT set still emits Claude-shaped nested additionalContext" \
    "nested" \
    "" \
    "" \
    "$cursor_home" \
    CURSOR_PLUGIN_ROOT="$REPO_ROOT" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    bash "$HOOK_UNDER_TEST"

legacy_home="$(make_home legacy-warning-removed)"
mkdir -p "$legacy_home/.config/superpowers/skills"
assert_command_output \
    "SessionStart omits obsolete legacy custom-skill warning" \
    "nested" \
    "" \
    "Superpowers now uses"$'\037'"~/.config/superpowers/skills"$'\037'"~/.claude/skills"$'\037'"legacy" \
    "$legacy_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    bash "$HOOK_UNDER_TEST"

# Regression for #2310: Claude Code can spawn SessionStart:startup hooks with
# a broken/empty PATH (anthropics/claude-code#43127). session-start and
# run-hook.cmd's Unix half both shell out to external binaries (dirname, cat)
# that an empty PATH cannot resolve, even though bash itself was invoked by
# absolute path. Every call here should use bash's own builtins/redirection
# instead, so an empty PATH must not change the result.
bash_bin="$(command -v bash)"

broken_path_home="$(make_home broken-path)"
assert_command_output \
    "session-start with empty PATH still emits nested additionalContext" \
    "nested" \
    "" \
    "" \
    "$broken_path_home" \
    PATH="" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    "$bash_bin" "$HOOK_UNDER_TEST"

broken_path_wrapper_home="$(make_home broken-path-wrapper)"
assert_command_output \
    "run-hook.cmd with empty PATH still dispatches session-start" \
    "nested" \
    "" \
    "" \
    "$broken_path_wrapper_home" \
    PATH="" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    "$bash_bin" "$WRAPPER_UNDER_TEST" session-start

# Run by bare filename from inside hooks/ ($0 has no slash), the plugin root
# must still resolve.
bare_name_home="$(make_home bare-name)"
assert_command_output \
    "session-start run by bare filename from hooks/ still emits nested additionalContext" \
    "nested" \
    "" \
    "" \
    "$bare_name_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    "$bash_bin" -c 'cd "$1" && exec "$2" session-start' _ "$REPO_ROOT/hooks" "$bash_bin"

bare_name_wrapper_home="$(make_home bare-name-wrapper)"
assert_command_output \
    "run-hook.cmd run by bare filename from hooks/ still dispatches session-start" \
    "nested" \
    "" \
    "" \
    "$bare_name_wrapper_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    "$bash_bin" -c 'cd "$1" && exec "$2" run-hook.cmd session-start' _ "$REPO_ROOT/hooks" "$bash_bin"

# run-hook.cmd's Windows half starts bash with a backslash path
# (C:\...\hooks\session-start), so $0 can use \ as its separator. The skill
# must still be found. On Windows use the real Windows path; elsewhere build
# a plugin root whose hook is reached through a name containing a backslash.
backslash_home="$(make_home backslash)"
if command -v cygpath >/dev/null 2>&1; then
    backslash_cwd="$REPO_ROOT"
    backslash_hook="$(cygpath -w "$HOOK_UNDER_TEST")"
else
    backslash_cwd="$TEST_ROOT/backslash/root"
    mkdir -p "$backslash_cwd"
    ln -s "$REPO_ROOT/hooks" "$backslash_cwd/hooks"
    ln -s "$REPO_ROOT/skills" "$backslash_cwd/skills"
    ln -s "$REPO_ROOT/hooks/session-start" "$backslash_cwd/hooks\\session-start"
    backslash_hook='hooks\session-start'
fi
assert_command_output \
    "session-start reached through a backslash path still reads the skill" \
    "nested" \
    "" \
    "Error reading using-superpowers skill" \
    "$backslash_home" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    "$bash_bin" -c 'cd "$1" && exec "$2" "$3"' _ "$backslash_cwd" "$bash_bin" "$backslash_hook"

# When cat is on PATH, the JSON must still go through it: the pipe absorbs
# EPIPE on Windows + Git Bash (#1612). The stub records that it ran.
cat_stub_dir="$TEST_ROOT/cat-stub/bin"
cat_marker="$TEST_ROOT/cat-stub/used"
mkdir -p "$cat_stub_dir"
printf '#!%s\n: > "%s"\nexec /bin/cat "$@"\n' "$bash_bin" "$cat_marker" > "$cat_stub_dir/cat"
chmod +x "$cat_stub_dir/cat"
cat_stub_home="$(make_home cat-stub)"
assert_command_output \
    "session-start with cat on PATH emits nested additionalContext" \
    "nested" \
    "" \
    "" \
    "$cat_stub_home" \
    PATH="$cat_stub_dir" \
    CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    "$bash_bin" "$HOOK_UNDER_TEST"
if [[ -f "$cat_marker" ]]; then
    pass "session-start pipes its JSON through cat when cat is on PATH"
else
    fail "session-start pipes its JSON through cat when cat is on PATH"
fi

# The hook's header must name castor, not the upstream plugin.
header_line="$(sed -n 2p "$HOOK_UNDER_TEST")"
expected_header='# SessionStart hook for the castor plugin (adapted from superpowers)'
if [[ "$header_line" == "$expected_header" ]]; then
    pass "session-start header names the castor plugin"
else
    fail "session-start header names the castor plugin"
    echo "    expected line 2: $expected_header"
    echo "    actual line 2:   $header_line"
fi

# An unreadable using-castor skill must be reported on stderr and in the
# injected context, not injected as instruction-looking text. Why: the old
# fallback put "Error reading using-superpowers skill" into the model's context
# as if it were instructions while stderr stayed empty, so the session started
# without its skill and nobody was told.
# The hook resolves its plugin root from $0, so a copy of hooks/ plus the one
# skill it reads is a complete plugin root for this test.
unreadable_root="$TEST_ROOT/unreadable-skill/plugin"
unreadable_home="$(make_home unreadable-skill)"
unreadable_skill="$unreadable_root/skills/using-castor/SKILL.md"
mkdir -p "$unreadable_root/skills/using-castor"
cp -R "$REPO_ROOT/hooks" "$unreadable_root/hooks"
cp "$REPO_ROOT/skills/using-castor/SKILL.md" "$unreadable_skill"

run_copied_hook() {
    # Sets hook_rc, hook_stdout, hook_stderr for the copied plugin.
    local errfile="$TEST_ROOT/unreadable-skill/stderr"
    hook_rc=0
    hook_stdout="$(env -i PATH="${PATH:-}" HOME="$unreadable_home" \
        CLAUDE_PLUGIN_ROOT="$unreadable_root" \
        bash "$unreadable_root/hooks/session-start" 2>"$errfile")" || hook_rc=$?
    hook_stderr="$(<"$errfile")"
}

# Positive twin: readable skill gives its content and a silent stderr.
skill_first_line="$(sed -n 1p "$unreadable_skill")"
run_copied_hook
twin_context="$(printf '%s' "$hook_stdout" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || true)"
if [[ "$hook_rc" -eq 0 && -z "$hook_stderr" && -n "$skill_first_line" \
    && "$twin_context" == *"$skill_first_line"* \
    && "$twin_context" != *"failed to load"* \
    && "$twin_context" != *"Error reading using-superpowers skill"* ]]; then
    pass "session-start with readable skill injects its content and writes nothing to stderr"
else
    fail "session-start with readable skill injects its content and writes nothing to stderr"
    echo "    rc=$hook_rc stderr=[$hook_stderr]"
    echo "    expected context to contain skill line: $skill_first_line"
fi

chmod 000 "$unreadable_skill"
if [[ "$(id -u)" -eq 0 ]] || [[ -r "$unreadable_skill" ]]; then
    echo "  [SKIP] session-start with unreadable skill (chmod 000 does not block reads here: running as root or on a filesystem that ignores modes)"
else
    run_copied_hook
    unreadable_context="$(printf '%s' "$hook_stdout" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || true)"
    unreadable_problems=()
    [[ "$hook_rc" -eq 0 ]] || unreadable_problems+=("exit code was $hook_rc, expected 0")
    [[ "$hook_stderr" == *"cannot read"* ]] || unreadable_problems+=("stderr lacks 'cannot read': [$hook_stderr]")
    [[ "$hook_stderr" == *"skills/using-castor/SKILL.md"* ]] || unreadable_problems+=("stderr lacks 'skills/using-castor/SKILL.md': [$hook_stderr]")
    [[ "$unreadable_context" == *"failed to load"* ]] || unreadable_problems+=("additionalContext lacks 'failed to load'")
    [[ "$unreadable_context" == *"using-castor skill failed to load"* ]] || unreadable_problems+=("additionalContext lacks the using-castor fallback message")
    [[ "$unreadable_context" == *"$unreadable_skill"* ]] || unreadable_problems+=("additionalContext lacks the skill path $unreadable_skill")
    [[ "$unreadable_context" != *"Error reading using-superpowers skill"* ]] || unreadable_problems+=("additionalContext still contains 'Error reading using-superpowers skill'")
    if [[ "${#unreadable_problems[@]}" -eq 0 ]]; then
        pass "session-start with unreadable skill warns on stderr and reports the load failure in context"
    else
        fail "session-start with unreadable skill warns on stderr and reports the load failure in context"
        printf '    %s\n' "${unreadable_problems[@]}"
    fi
fi
chmod 644 "$unreadable_skill" 2>/dev/null || true

if [[ "$FAILURES" -gt 0 ]]; then
    echo "STATUS: FAILED ($FAILURES failure(s))"
    exit 1
fi

echo "STATUS: PASSED"
