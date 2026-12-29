#!/usr/bin/env bash
# Structural checks for castor's own skills and agents: frontmatter, description
# shape, size budgets, read-only reviewer tools, castor:<name> references that
# resolve, no local paths or emails, and the lld-reviewer rubric item format.
# Content quality is judged by reviewers; this script checks only what a shell can.
# Takes no arguments. The repo root is $SCRIPT_DIR/../..
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AGENTS_DIR="$REPO_ROOT/agents"
LLD="$AGENTS_DIR/lld-reviewer.md"
# Rubric files whose item lines are checked (11-13). Why: D4 moved the rubric out of
# lld-reviewer so lld-writer reads the same items.
RUBRICS="shared/lld-rubric.md"

SKILLS="implement-feature spec-review castor-init worktree code-review commit share-pr commit-and-share-pr pr-review resolve-pr-comments improve-agents"
# Skills only the human invokes; each must set disable-model-invocation: true.
# Why: D7, so a model never runs a skill that writes the manifest or creates worktrees on its own.
USER_ONLY_SKILLS="castor-init worktree code-review pr-review improve-agents"
# Skills Claude may also start itself when the user asks in plain words; none may
# set disable-model-invocation. Why: commit-and-share-pr must be startable exactly
# like the two skills it runs, or "commit and open a PR" never reaches it.
MODEL_SKILLS="commit share-pr commit-and-share-pr"
FIXTURE="$SCRIPT_DIR/fixtures/bad-plan.md"

SKILL_BYTES_MAX=9216
DESCRIPTION_CHARS_MAX=1024
AGENT_BYTES_MAX=16384
# Agents allowed Write/Edit (WRITE_AGENTS) or Agent (ORCHESTRATORS); every other
# agent must have neither. Why: a reviewer that can edit or spawn can change what
# it judges.
WRITE_AGENTS="test-writer code-writer agents-improver chore-runner"
ORCHESTRATORS="work-manager code-reviewer agents-improver chore-runner"
# Agents that must name their own convention file within the first 20 body
# lines. Later slices append lld-reviewer, lld-writer and the rest.
# Why: each agent reads .claude/castor/<agent>.md first (for example
# `agents/lld-reviewer.md` `## Before reviewing`), so a repo can add per-agent
# conventions without editing the plugin.
CONVENTION_AGENTS="test-writer code-writer work-manager lld-reviewer lld-writer hld-writer agents-improver stale-cleaner chore-runner"
# Paths that must stay free of local paths and emails; absent paths are skipped.
# Why: the repo is public.
LEAK_PATHS="skills/implement-feature skills/spec-review skills/castor-init skills/worktree skills/code-review skills/pr-review skills/commit skills/share-pr skills/commit-and-share-pr skills/resolve-pr-comments skills/improve-agents agents shared docs/contract.md docs/migration.md tests/castor/fixtures"
RUBRIC_RE='^- \*\*lld\.(tree|stack|sig|slice)-[a-z0-9-]+\*\* \((BLOCKER|WARNING|SUGGESTION)\)'
LEAK_RE='/Users/|/home/|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'

PASSES=0
FAILURES=0

pass() { echo "  [PASS] $1"; PASSES=$((PASSES + 1)); }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

# Frontmatter: lines between the first and second '---', first line must be '---'.
frontmatter_of() {
  awk 'NR==1 && $0!="---"{exit} NR>1 && $0=="---"{exit} NR>1{print}' "$1"
}

# Value of a frontmatter key, including indented continuation lines, joined by spaces.
fm_value() {
  printf '%s\n' "$1" | awk -v key="$2" '
    index($0, key ":") == 1 { sub("^" key ":[ ]*", ""); print; found=1; next }
    found && /^[ ]/ { print; next }
    found { exit }' | tr '\n' ' ' | sed 's/ *$//'
}

byte_size() { wc -c < "$1" | tr -d ' '; }

# leak_check <label> <file...>: pass only on grep rc 1 (no match). A match (rc 0)
# or a grep error (rc 2+, e.g. an unreadable file) fails, so errors never read as clean.
leak_check() {
  local label="$1" out rc
  shift
  out="$(grep -nE "$LEAK_RE" "$@" /dev/null)"
  rc=$?
  if [ "$rc" -eq 1 ]; then
    pass "$label"
  elif [ "$rc" -eq 0 ]; then
    fail "$label"
    printf '%s\n' "$out" | head -10 | sed 's/^/    /'
  else
    fail "$label (grep error, rc=$rc)"
    printf '%s\n' "$out" | head -10 | sed 's/^/    /'
  fi
}

# check <label> <command...>: pass when the command succeeds. The label is written
# once, so the pass and fail messages cannot drift apart.
check() {
  local label="$1"
  shift
  if "$@"; then
    pass "$label"
  else
    fail "$label"
  fi
}

# absent_check <label> <ERE> <file...>: case-insensitive; pass only on grep rc 1,
# as in leak_check. Why: `if hits=$(grep ...)` reads rc 2 (a missing or unreadable
# file) as no match, so a renamed file would pass its own absence check.
absent_check() {
  local label="$1" re="$2" out rc
  shift 2
  out="$(grep -niE -- "$re" "$@" /dev/null 2>&1)"
  rc=$?
  if [ "$rc" -eq 1 ]; then
    pass "$label"
    return
  elif [ "$rc" -eq 0 ]; then
    fail "$label"
  else
    fail "$label (grep error, rc=$rc)"
  fi
  printf '%s\n' "$out" | sed "s|$REPO_ROOT/||" | head -10 | cut -c1-120 | sed 's/^/      /'
}

echo "castor skills and agents structure"

FILES_UNDER_TEST=()

# --- skills: checks 1-3 ---------------------------------------------------
for name in $SKILLS; do
  skill_md="$REPO_ROOT/skills/$name/SKILL.md"
  if [ ! -f "$skill_md" ]; then
    fail "skills/$name/SKILL.md exists"
    continue
  fi
  pass "skills/$name/SKILL.md exists"
  FILES_UNDER_TEST+=("$skill_md")

  fm="$(frontmatter_of "$skill_md")"
  if printf '%s\n' "$fm" | grep -q "^name: $name\$"; then
    pass "skills/$name frontmatter name is $name"
  else
    fail "skills/$name frontmatter name is $name"
  fi

  description="$(fm_value "$fm" description)"
  case "$description" in
    "Use when"*) pass "skills/$name description starts with 'Use when'" ;;
    *) fail "skills/$name description starts with 'Use when' (got: ${description:0:60})" ;;
  esac
  if [ "${#description}" -le "$DESCRIPTION_CHARS_MAX" ]; then
    pass "skills/$name description within $DESCRIPTION_CHARS_MAX chars (${#description})"
  else
    fail "skills/$name description within $DESCRIPTION_CHARS_MAX chars (${#description})"
  fi

  size="$(byte_size "$skill_md")"
  if [ "$size" -le "$SKILL_BYTES_MAX" ]; then
    pass "skills/$name/SKILL.md within $SKILL_BYTES_MAX bytes ($size)"
  else
    fail "skills/$name/SKILL.md within $SKILL_BYTES_MAX bytes ($size)"
  fi
done

# --- user-only skills: disable-model-invocation (D7) ----------------------
for name in $USER_ONLY_SKILLS; do
  skill_md="$REPO_ROOT/skills/$name/SKILL.md"
  if [ ! -f "$skill_md" ]; then
    fail "skills/$name sets disable-model-invocation: true (file missing)"
    continue
  fi
  if frontmatter_of "$skill_md" | grep -qE '^disable-model-invocation:[ ]*true[ ]*$'; then
    pass "skills/$name sets disable-model-invocation: true"
  else
    fail "skills/$name sets disable-model-invocation: true"
  fi
done

# --- agents: checks 4-7 ---------------------------------------------------
agent_count=0
for agent_md in "$AGENTS_DIR"/*.md; do
  [ -f "$agent_md" ] || continue
  agent_count=$((agent_count + 1))
  base="$(basename "$agent_md" .md)"
  FILES_UNDER_TEST+=("$agent_md")

  fm="$(frontmatter_of "$agent_md")"
  fm_name="$(fm_value "$fm" name)"
  if [ "$fm_name" = "$base" ]; then
    pass "agents/$base.md frontmatter name matches basename"
  else
    fail "agents/$base.md frontmatter name matches basename (got: $fm_name)"
  fi

  description="$(fm_value "$fm" description)"
  case "$description" in
    *"Use when"*) pass "agents/$base.md description contains 'Use when'" ;;
    *) fail "agents/$base.md description contains 'Use when'" ;;
  esac
  case "$description" in
    *"Does NOT"*) pass "agents/$base.md description contains 'Does NOT'" ;;
    *) fail "agents/$base.md description contains 'Does NOT'" ;;
  esac

  if printf '%s\n' "$fm" | grep -q '^model:'; then
    pass "agents/$base.md frontmatter has model:"
  else
    fail "agents/$base.md frontmatter has model:"
  fi
  if printf '%s\n' "$fm" | grep -q '^tools:'; then
    pass "agents/$base.md frontmatter has tools:"
  else
    fail "agents/$base.md frontmatter has tools:"
  fi

  tools="$(fm_value "$fm" tools)"
  has_write=0
  has_agent=0
  printf '%s' "$tools" | grep -qE '(^|[^A-Za-z])(Write|Edit)([^A-Za-z]|$)' && has_write=1
  printf '%s' "$tools" | grep -qE '(^|[^A-Za-z])Agent([^A-Za-z]|$)' && has_agent=1
  case " $WRITE_AGENTS " in
    *" $base "*)
      if [ "$has_write" -eq 1 ]; then
        pass "agents/$base.md is a write agent and has Write/Edit"
      else
        fail "agents/$base.md is a write agent and has Write/Edit (tools: $tools)"
      fi ;;
    *)
      if [ "$has_write" -eq 0 ]; then
        pass "agents/$base.md tools has neither Write nor Edit"
      else
        fail "agents/$base.md tools has neither Write nor Edit (tools: $tools)"
      fi ;;
  esac
  case " $ORCHESTRATORS " in
    *" $base "*)
      if [ "$has_agent" -eq 1 ]; then
        pass "agents/$base.md is an orchestrator and has Agent"
      else
        fail "agents/$base.md is an orchestrator and has Agent (tools: $tools)"
      fi ;;
    *)
      if [ "$has_agent" -eq 0 ]; then
        pass "agents/$base.md tools does not include Agent"
      else
        fail "agents/$base.md tools does not include Agent (tools: $tools)"
      fi ;;
  esac
done
if [ "$agent_count" -eq 0 ]; then
  fail "agents/*.md has at least one agent"
fi

# --- agent size budget: check 8 (D24: one cap for every agent) -------------
for agent_md in "$AGENTS_DIR"/*.md; do
  [ -f "$agent_md" ] || continue
  base="$(basename "$agent_md" .md)"
  size="$(byte_size "$agent_md")"
  if [ "$size" -le "$AGENT_BYTES_MAX" ]; then
    pass "agents/$base.md within $AGENT_BYTES_MAX bytes ($size)"
  else
    fail "agents/$base.md within $AGENT_BYTES_MAX bytes ($size)"
  fi
done

# --- castor:<name> references resolve: check 9 -----------------------------
# The pattern needs a letter or digit after the colon, so the alias sentence's
# 'castor:<name>' is never matched.
unresolved=""
if [ "${#FILES_UNDER_TEST[@]}" -gt 0 ]; then
  while IFS= read -r token; do
    ref="${token#castor:}"
    if [ -f "$REPO_ROOT/skills/$ref/SKILL.md" ] || [ -f "$AGENTS_DIR/$ref.md" ]; then
      continue
    fi
    unresolved="$unresolved $token"
  done < <(grep -hoE 'castor:[a-z0-9][a-z0-9-]*' "${FILES_UNDER_TEST[@]}" | sort -u)
fi
if [ -z "$unresolved" ]; then
  pass "every castor:<name> reference resolves to a skill or agent"
else
  fail "every castor:<name> reference resolves to a skill or agent"
  echo "    unresolved:$unresolved"
fi

# --- no local paths or emails: check 10 ------------------------------------
if [ "${#FILES_UNDER_TEST[@]}" -gt 0 ]; then
  leak_check "no /Users/, /home/ or email address in skills and agents" "${FILES_UNDER_TEST[@]}"
else
  fail "no /Users/, /home/ or email address in skills and agents (no files found)"
fi

# --- convention file named in the first 20 body lines (agents/lld-reviewer.md `## Before reviewing`) -----------------
for base in $CONVENTION_AGENTS; do
  f="$AGENTS_DIR/$base.md"
  if [ ! -f "$f" ]; then
    fail "agents/$base.md names .claude/castor/$base.md in its first 20 body lines (file missing)"
    continue
  fi
  # Body = everything after the closing '---' of the frontmatter.
  if awk 'NR==1{next} !b && $0=="---"{b=1; next} b{n++; if(n<=20) print}' "$f" \
      | grep -qF ".claude/castor/$base.md"; then
    pass "agents/$base.md names .claude/castor/$base.md in its first 20 body lines"
  else
    fail "agents/$base.md names .claude/castor/$base.md in its first 20 body lines"
  fi
done

# --- leak scan over LEAK_PATHS: absent paths are skipped --------------------
leak_targets=()
for p in $LEAK_PATHS; do
  [ -e "$REPO_ROOT/$p" ] && leak_targets+=("$REPO_ROOT/$p")
done
if [ "${#leak_targets[@]}" -gt 0 ]; then
  leak_files=()
  while IFS= read -r f; do leak_files+=("$f"); done < <(find "${leak_targets[@]}" -type f | sort)
  if [ "${#leak_files[@]}" -gt 0 ]; then
    leak_check "no /Users/, /home/ or email address under LEAK_PATHS" "${leak_files[@]}"
  fi
fi

# --- rubric files: checks 11-13 ---------------------------------------------
for rel in $RUBRICS; do
  rf="$REPO_ROOT/$rel"
  if [ -f "$rf" ]; then
    items="$(grep -n '^- \*\*lld\.' "$rf" || true)"
    if [ -n "$items" ]; then
      pass "$rel has rubric item lines"
    else
      fail "$rel has rubric item lines"
    fi

    malformed="$(printf '%s\n' "$items" | grep -v '^$' | grep -vE "^[0-9]+:${RUBRIC_RE#^}" || true)"
    if [ -z "$malformed" ]; then
      pass "$rel: every rubric item line matches the item format"
    else
      fail "$rel: every rubric item line matches the item format"
      printf '%s\n' "$malformed" | head -10 | sed 's/^/    /'
    fi

    ids="$(printf '%s\n' "$items" | grep -v '^$' | sed -E 's/^[0-9]+:- \*\*(lld\.[^*]*)\*\*.*/\1/')"
    dupes="$(printf '%s\n' "$ids" | grep -v '^$' | sort | uniq -d || true)"
    if [ -z "$dupes" ]; then
      pass "$rel: rubric ids are unique"
    else
      fail "$rel: rubric ids are unique"
      printf '%s\n' "$dupes" | sed 's/^/    duplicate: /'
    fi

    no_why="$(printf '%s\n' "$items" | grep -v '^$' | grep -v 'Why:' || true)"
    if [ -z "$no_why" ]; then
      pass "$rel: every rubric item line contains 'Why:'"
    else
      fail "$rel: every rubric item line contains 'Why:'"
      printf '%s\n' "$no_why" | head -10 | sed 's/^/    /'
    fi
  else
    fail "$rel has rubric item lines (file missing)"
    fail "$rel: every rubric item line matches the item format (file missing)"
    fail "$rel: rubric ids are unique (file missing)"
    fail "$rel: every rubric item line contains 'Why:' (file missing)"
  fi
done

# share-pr points to the task checklist procedure, which runs pr-checklist. Why: a
# renamed file would silently drop the checklist.
SHARE_PR="$REPO_ROOT/skills/share-pr/SKILL.md"
if [ -f "$SHARE_PR" ] && grep -qF 'shared/task-checklist.md' "$SHARE_PR" \
    && [ -f "$REPO_ROOT/shared/task-checklist.md" ] \
    && [ -f "$REPO_ROOT/shared/pr-checklist" ] && [ -x "$REPO_ROOT/shared/pr-checklist" ]; then
  pass "skills/share-pr/SKILL.md points to shared/task-checklist.md, and shared/pr-checklist is executable"
else
  fail "skills/share-pr/SKILL.md points to shared/task-checklist.md, and shared/pr-checklist is executable"
fi

# A body rewrite in share-pr keeps the block between the two markers. Why:
# without that rule a routine PR update deletes the task record.
for marker in 'castor-tasks:start' 'castor-tasks:end'; do
  if [ -f "$SHARE_PR" ] && grep -qF "$marker" "$SHARE_PR"; then
    pass "skills/share-pr/SKILL.md names $marker"
  else
    fail "skills/share-pr/SKILL.md names $marker"
  fi
done

# The background hand-off leaves a checklist add or refresh in the main thread, and
# a chore reports the checklist. Why: the hand-off pushes, and a chore's result is
# all the user sees of it.
if [ -f "$REPO_ROOT/shared/background-chore.md" ] \
    && grep -qF 'task checklist add or refresh is not a chore' "$REPO_ROOT/shared/background-chore.md"; then
  pass "shared/background-chore.md keeps a task checklist add or refresh out of the chore"
else
  fail "shared/background-chore.md keeps a task checklist add or refresh out of the chore"
fi
if [ -f "$REPO_ROOT/agents/chore-runner.md" ] \
    && grep -qF 'the task checklist result' "$REPO_ROOT/agents/chore-runner.md"; then
  pass "agents/chore-runner.md reports the task checklist result"
else
  fail "agents/chore-runner.md reports the task checklist result"
fi

# The checklist procedure keeps two rules: add and refresh push nothing, and a
# subagent run shows the main thread only the result it returns. Why: no script
# test reads this prose, so dropping either rule would go unnoticed.
TASK_CHECKLIST="$REPO_ROOT/shared/task-checklist.md"
for phrase in 'pushes nothing' 'result it returns'; do
  if [ -f "$TASK_CHECKLIST" ] && grep -qF "$phrase" "$TASK_CHECKLIST"; then
    pass "shared/task-checklist.md contains '$phrase'"
  else
    fail "shared/task-checklist.md contains '$phrase'"
  fi
done

# lld-reviewer reads the shared rubric and holds no item lines of its own (D4).
if [ -f "$LLD" ]; then
  if grep -qF 'shared/lld-rubric.md' "$LLD"; then
    pass "agents/lld-reviewer.md references shared/lld-rubric.md"
  else
    fail "agents/lld-reviewer.md references shared/lld-rubric.md"
  fi
  if grep -q '^- \*\*lld\.' "$LLD"; then
    fail "agents/lld-reviewer.md has no '- **lld.' lines"
  else
    pass "agents/lld-reviewer.md has no '- **lld.' lines"
  fi
else
  fail "agents/lld-reviewer.md references shared/lld-rubric.md (file missing)"
  fail "agents/lld-reviewer.md has no '- **lld.' lines (file missing)"
fi

# lld-writer reads the same rubric. Why: D4, one rubric for writer and reviewer.
LLD_WRITER="$AGENTS_DIR/lld-writer.md"
if [ -f "$LLD_WRITER" ] && grep -qF 'shared/lld-rubric.md' "$LLD_WRITER"; then
  pass "agents/lld-writer.md references shared/lld-rubric.md"
else
  fail "agents/lld-writer.md references shared/lld-rubric.md"
fi

# Both rubric readers carry the BLOCKED exit (`agents/lld-reviewer.md` `## Rubric`,
# `agents/lld-writer.md` `## Before writing`). Why: a run without its rubric looks
# clean and is not (spec D4).
for base in lld-reviewer lld-writer; do
  if [ -f "$AGENTS_DIR/$base.md" ] \
      && grep -qF '## Status: BLOCKED (rubric unreadable)' "$AGENTS_DIR/$base.md"; then
    pass "agents/$base.md has the '## Status: BLOCKED (rubric unreadable)' exit"
  else
    fail "agents/$base.md has the '## Status: BLOCKED (rubric unreadable)' exit"
  fi
done

# The rubric move is verbatim: 34 items, the Setup count in S4.2. Why: a dropped
# item silently weakens every review.
RUBRIC_COUNT_EXPECTED=34
rubric_count="$(grep -c '^- \*\*lld\.' "$REPO_ROOT/shared/lld-rubric.md" 2>/dev/null || true)"
if [ "$rubric_count" = "$RUBRIC_COUNT_EXPECTED" ]; then
  pass "shared/lld-rubric.md has exactly $RUBRIC_COUNT_EXPECTED rubric items"
else
  fail "shared/lld-rubric.md has exactly $RUBRIC_COUNT_EXPECTED rubric items (found ${rubric_count:-none})"
fi

# --- contract edge cases E5 and E6: text-presence checks ------------------
# docs/castor/specs/2026-12-05-contract-edge-cases.md `### E5` and `### E6`.
# Most checks pin key tokens, not exact wording, so a rewording passes and a
# removal fails; the E5 checks assert whole sentences (see there).

# window_has <file> <anchor> <needle> <radius>: true when <needle> appears on a
# line within <radius> lines of a line containing <anchor> (fixed strings).
window_has() {
  awk -v anchor="$2" -v needle="$3" -v radius="$4" '
    { line[NR] = $0 }
    index($0, anchor) { a[++n] = NR }
    END {
      for (i = 1; i <= n; i++)
        for (j = a[i] - radius; j <= a[i] + radius; j++)
          if (j >= 1 && j <= NR && index(line[j], needle)) found = 1
      exit found ? 0 : 1
    }' "$1"
}

# line_has_all <file> <token...>: true when one line contains every token
# (fixed strings). A leading '!' on a token means the line must NOT contain it.
line_has_all() {
  local file="$1"
  shift
  # Tokens are joined with the ASCII unit separator (\034), not a newline: BSD awk
  # rejects a newline inside -v.
  awk -v toks="$(printf '%s\034' "$@")" '
    BEGIN { n = split(toks, t, "\034") - 1 }
    {
      ok = 1
      for (i = 1; i <= n; i++) {
        tok = t[i]
        if (substr(tok, 1, 1) == "!") { if (index($0, substr(tok, 2))) ok = 0 }
        else if (!index($0, tok)) ok = 0
      }
      if (ok) { found = 1; exit }
    }
    END { exit found ? 0 : 1 }' "$file"
}

# E5: both places that hand the human `git worktree remove --force <path>` say to
# run it only when no other review of this PR is running. Why: `--force` removes a
# worktree regardless of what is using it, so run beside another review of the same
# PR it deletes the files that review is reading.
# Each check anchors on the existing prose of its step, not on the bare command, so
# deleting the phrase from one step cannot be covered by the other.
CODE_REVIEWER="$AGENTS_DIR/code-reviewer.md"
# The whole sentence is asserted, not a phrase. Why: a bare phrase can survive in a
# sentence that no longer tells the human to wait. The two sentences differ in case
# (`Say` / `say`), so one place cannot cover the other.
E5_STEP2='Say to run it only when no other review of this PR is running.'
E5_STEP7='say to run it only when no other review of this PR is running.'
# Step 2 (`create` failed, `<path> already exists`, a leftover worktree): the case
# spec E5 exists for.
if [ -f "$CODE_REVIEWER" ] \
    && window_has "$CODE_REVIEWER" 'already exists' "$E5_STEP2" 1; then
  pass "agents/code-reviewer.md step 2 (leftover worktree) has the sentence: $E5_STEP2"
else
  fail "agents/code-reviewer.md step 2 (leftover worktree) has the sentence: $E5_STEP2"
fi
# Step 7 (removal failed, manual command under `## Agents`).
if [ -f "$CODE_REVIEWER" ] \
    && window_has "$CODE_REVIEWER" 'If removal fails' "$E5_STEP7" 1; then
  pass "agents/code-reviewer.md step 7 (removal failed) has the sentence: $E5_STEP7"
else
  fail "agents/code-reviewer.md step 7 (removal failed) has the sentence: $E5_STEP7"
fi

# E6: sources.md guards ENC at 200 characters and documents the two limits.
# Why: Claude Code hashes a project-dir name over 200 characters, so a name match
# silently finds nothing, which reads like a quiet fortnight.
SOURCES="$REPO_ROOT/skills/improve-agents/references/sources.md"

# The guard is run, not grepped. Why: a text match on `${#ENC}` and `200` passes
# `-le 2000`, `-ge 200` or a deleted `|| { ...; exit 1; }` tail, and a guard that
# silently stops guarding brings back the quiet fortnight: a project path over 200
# characters matches no Claude project directory and the run reports nothing.
# run_guard <guard line> <length>: runs the line with ENC set to <length> 'a's in a
# subshell, so its `exit 1` ends only the subshell. Sets GUARD_OUT (stdout and
# stderr) and GUARD_RC.
run_guard() {
  local enc
  enc="$(printf '%*s' "$2" '' | tr ' ' a)"
  # shellcheck disable=SC2034  # ENC is read by the guard line that eval runs
  GUARD_OUT="$(ENC="$enc"; eval "$1" 2>&1)"
  GUARD_RC=$?
}

# Exactly one line must hold `${#ENC}`: none means the guard is gone (fail, not
# skip), and several would mean prose is mixed in with the code and would be run.
GUARD_LINE=""
guard_count=0
if [ -f "$SOURCES" ]; then
  guard_count="$(grep -cF '${#ENC}' "$SOURCES")"
  GUARD_LINE="$(grep -F '${#ENC}' "$SOURCES" | head -1)"
fi
if [ "$guard_count" -eq 1 ]; then
  pass "sources.md holds exactly one line that tests \${#ENC}"
else
  fail "sources.md holds exactly one line that tests \${#ENC} (found $guard_count)"
fi

# 200 characters is the longest name Claude Code keeps unhashed: the guard must pass
# silently.
if [ "$guard_count" -eq 1 ]; then
  run_guard "$GUARD_LINE" 200
  if [ "$GUARD_RC" -eq 0 ] && [ -z "$GUARD_OUT" ]; then
    pass "sources.md guard accepts an ENC of 200 characters silently"
  else
    fail "sources.md guard accepts an ENC of 200 characters silently (rc=$GUARD_RC, output: $GUARD_OUT)"
  fi
else
  fail "sources.md guard accepts an ENC of 200 characters silently (no single guard line to run)"
fi

# 201 characters is hashed: the guard must stop the run (rc 1) with a message that
# names the limit, so the stop is never silent.
if [ "$guard_count" -eq 1 ]; then
  run_guard "$GUARD_LINE" 201
  case "$GUARD_OUT" in *200*) guard_says_200=1 ;; *) guard_says_200=0 ;; esac
  if [ "$GUARD_RC" -eq 1 ] && [ "$guard_says_200" -eq 1 ]; then
    pass "sources.md guard rejects an ENC of 201 characters with exit 1 and a message naming 200"
  else
    fail "sources.md guard rejects an ENC of 201 characters with exit 1 and a message naming 200 (rc=$GUARD_RC, output: $GUARD_OUT)"
  fi
else
  fail "sources.md guard rejects an ENC of 201 characters with exit 1 and a message naming 200 (no single guard line to run)"
fi

# The guard's own message also says 200 and hash, so the sentence check skips any
# line holding '${#ENC}'; otherwise deleting the sentence would still pass.
if [ -f "$SOURCES" ] && line_has_all "$SOURCES" '200' 'hash' '!${#ENC}'; then
  pass "sources.md says a name over 200 characters is hashed by Claude Code"
else
  fail "sources.md says a name over 200 characters is hashed by Claude Code"
fi

# A worktree dir (`ENC--worktrees-<name>`) can pass 200 while ENC does not; the
# guard misses it. Why: sources.md must state the known limit so a silent empty
# match on a long worktree name is not read as a quiet fortnight.
if [ -f "$SOURCES" ] && line_has_all "$SOURCES" '--worktrees-' '200' 'match'; then
  pass "sources.md says a worktree dir passing 200 characters is not matched"
else
  fail "sources.md says a worktree dir passing 200 characters is not matched"
fi

# agents-improver: a gather snippet that exits non-zero ends the run with the
# snippet's own output under `## Status: BLOCKED`. Why: a failed snippet (such as
# the ENC guard) otherwise yields empty files, and an empty gather reads like a
# quiet fortnight; the output is the only place the cause is named.
# window_has_all <file> <anchor> <radius> <needle...>: true when, around some line
# containing <anchor> (radius lines either side), every needle appears.
window_has_all() {
  local file="$1" anchor="$2" radius="$3"
  shift 3
  awk -v anchor="$anchor" -v radius="$radius" -v toks="$(printf '%s\034' "$@")" '
    BEGIN { n = split(toks, t, "\034") - 1 }
    { line[NR] = $0 }
    index($0, anchor) { a[++m] = NR }
    END {
      for (i = 1; i <= m; i++) {
        text = ""
        for (j = a[i] - radius; j <= a[i] + radius; j++)
          if (j >= 1 && j <= NR) text = text "\n" line[j]
        ok = 1
        for (k = 1; k <= n; k++) if (!index(text, t[k])) ok = 0
        if (ok) found = 1
      }
      exit found ? 0 : 1
    }' "$file"
}
IMPROVER="$AGENTS_DIR/agents-improver.md"
if [ -f "$IMPROVER" ] \
    && window_has_all "$IMPROVER" 'snippet' 1 'BLOCKED' 'verbatim'; then
  pass "agents/agents-improver.md returns a failed snippet's output verbatim under ## Status: BLOCKED"
else
  fail "agents/agents-improver.md returns a failed snippet's output verbatim under ## Status: BLOCKED"
fi

# improve-agents: where the skill reads the agents-improver return, a return that
# starts with `## Status:` (BLOCKED or NEEDS_CONTEXT) is printed as it is and the
# run stops, with no commit, push or push question. Why: such a return has no
# `## Worktree` section, so without the rule it reads as an empty run with no cause
# and the guard messages in sources.md reach nobody.
# One line must hold both tokens: `## Status:` and `stop`, so a stray `stop` elsewhere
# or a `## Status:` mention with no stop does not pass.
IMPROVE_SKILL="$REPO_ROOT/skills/improve-agents/SKILL.md"
if [ -f "$IMPROVE_SKILL" ] \
    && line_has_all "$IMPROVE_SKILL" '## Status:' 'stop'; then
  pass "skills/improve-agents/SKILL.md stops on an agents-improver return that starts with ## Status:"
else
  fail "skills/improve-agents/SKILL.md stops on an agents-improver return that starts with ## Status:"
fi

# --- pending items P7 and P9: text checks ---------------------------------
# docs/castor/specs/2026-12-06-pending-items.md `### P7` and `### P9`.

# after_marker_has_all <file> <anchor> <marker> <token...>: on the first line holding
# <anchor> and <marker>, the text after the first <marker> contains every token
# (fixed strings; a leading '!' means it must NOT contain it).
after_marker_has_all() {
  local file="$1" anchor="$2" marker="$3"
  shift 3
  awk -v anchor="$anchor" -v marker="$marker" -v toks="$(printf '%s\034' "$@")" '
    BEGIN { n = split(toks, t, "\034") - 1 }
    index($0, anchor) && (p = index($0, marker)) {
      rest = substr($0, p + length(marker))
      ok = 1
      for (i = 1; i <= n; i++) {
        tok = t[i]
        if (substr(tok, 1, 1) == "!") { if (index(rest, substr(tok, 2))) ok = 0 }
        else if (!index(rest, tok)) ok = 0
      }
      if (ok) { found = 1; exit }
    }
    END { exit found ? 0 : 1 }' "$file"
}

# section_line_has_all <file> <heading> <token...>: one line inside the section that
# starts at the line equal to <heading> and ends before the next line starting
# with '## ' holds every token (fixed strings). Anchors the check to the section, not
# to the file.
section_line_has_all() {
  local file="$1" heading="$2"
  shift 2
  awk -v heading="$heading" -v toks="$(printf '%s\034' "$@")" '
    BEGIN { n = split(toks, t, "\034") - 1 }
    $0 == heading { inside = 1; next }
    /^## / { inside = 0 }
    inside {
      ok = 1
      for (i = 1; i <= n; i++) if (!index($0, t[i])) ok = 0
      if (ok) { found = 1; exit }
    }
    END { exit found ? 0 : 1 }' "$file"
}

# P7: the worktree base default no longer carries the inferred Why; the Why cites
# `shared/base-branch` and the literal default it replaced. Why: the old sentence
# ("guessing a base ...") was inferred, and no spec states it.
WORKTREE_SKILL="$REPO_ROOT/skills/worktree/SKILL.md"
if [ -f "$WORKTREE_SKILL" ] \
    && line_has_all "$WORKTREE_SKILL" 'With neither, it exits 1' '!guessing a base'; then
  pass "skills/worktree/SKILL.md base default no longer says 'guessing a base'"
else
  fail "skills/worktree/SKILL.md base default no longer says 'guessing a base'"
fi
# The base-default line already names `shared/base-branch` before its Why, so the
# tokens are matched only in the text after `Why:`.
if [ -f "$WORKTREE_SKILL" ] \
    && after_marker_has_all "$WORKTREE_SKILL" 'With neither, it exits 1' 'Why:' \
         'shared/base-branch' 'a literal default of'; then
  pass "skills/worktree/SKILL.md base default Why names shared/base-branch and 'a literal default of'"
else
  fail "skills/worktree/SKILL.md base default Why names shared/base-branch and 'a literal default of'"
fi

# P9: the improver's `## Return` says a `## Status:` return has that heading and none
# of the five. Why: the caller keys on that heading, and a reader of the Return
# section alone would add the five.
if [ -f "$IMPROVER" ] \
    && section_line_has_all "$IMPROVER" '## Return' \
         '## Status: BLOCKED' '## Status: NEEDS_CONTEXT' 'none of the five headings'; then
  pass "agents/agents-improver.md ## Return says a ## Status: return has none of the five headings"
else
  fail "agents/agents-improver.md ## Return says a ## Status: return has none of the five headings"
fi

# --- model-invocable skills: no disable-model-invocation -------------------
for name in $MODEL_SKILLS; do
  skill_md="$REPO_ROOT/skills/$name/SKILL.md"
  if [ -f "$skill_md" ] \
      && ! frontmatter_of "$skill_md" | grep -q '^disable-model-invocation:'; then
    pass "skills/$name does not set disable-model-invocation"
  else
    fail "skills/$name does not set disable-model-invocation"
  fi
done

# --- commit-and-share-pr: invokes both skills, copies neither ---------------
# Why: a copied step drifts from the skill that owns it, and a later fix to commit
# or share-pr would silently not apply here.
COMBO="$REPO_ROOT/skills/commit-and-share-pr/SKILL.md"
commit_at="$(grep -nF 'Invoke `castor:commit`' "$COMBO" 2>/dev/null | head -1 | cut -d: -f1)"
share_at="$(grep -nF 'Invoke `castor:share-pr`' "$COMBO" 2>/dev/null | head -1 | cut -d: -f1)"
if [ -n "$commit_at" ] && [ -n "$share_at" ] && [ "$commit_at" -lt "$share_at" ]; then
  pass "commit-and-share-pr invokes castor:commit, then castor:share-pr"
else
  fail "commit-and-share-pr invokes castor:commit, then castor:share-pr (lines: ${commit_at:-none}, ${share_at:-none})"
fi
if [ -f "$COMBO" ] && ! grep -qE 'git (-C [^ ]+ )?(add|commit|push)|gh pr (create|edit|merge|ready)' "$COMBO"; then
  pass "commit-and-share-pr holds no commit, push or PR commands of its own"
else
  fail "commit-and-share-pr holds no commit, push or PR commands of its own"
fi
if [ -f "$COMBO" ] && line_has_all "$COMBO" 'Never merge' 'Why:'; then
  pass "commit-and-share-pr says never to merge"
else
  fail "commit-and-share-pr says never to merge"
fi

# --- share-pr: the PR body opens with a Why/What block ---------------------
# The user copies this block from the PR into a chat message, so its shape is
# fixed in shared/pr-summary.md and share-pr points there.
SUMMARY_REF="$REPO_ROOT/shared/pr-summary.md"
SUMMARY_SHAPE='- <PR URL>

- Why:
  - <what was wrong or missing before this PR>
- What:
  - <what this PR changes>'

shape="$(awk '/^```markdown$/{b=1; next} b && /^```$/{exit} b' "$SUMMARY_REF" 2>/dev/null)"
if [ "$shape" = "$SUMMARY_SHAPE" ]; then
  pass "shared/pr-summary.md fixes the block: PR link, then Why and What bullets"
else
  fail "shared/pr-summary.md fixes the block: PR link, then Why and What bullets"
fi
if line_has_all "$REPO_ROOT/skills/share-pr/SKILL.md" \
    '${CLAUDE_PLUGIN_ROOT}/shared/pr-summary.md' 'Why:'; then
  pass "share-pr reads shared/pr-summary.md"
else
  fail "share-pr reads shared/pr-summary.md"
fi
# The block's Why replaces Problem. Why: keeping it would say the same thing
# twice in one PR body. Goals and user stories stay, one set per PR.
SHARE_MD="$REPO_ROOT/skills/share-pr/SKILL.md"
if ! grep -qF '## Problem' "$SHARE_MD"; then
  pass "share-pr writes no Problem section"
else
  fail "share-pr writes no Problem section"
fi
for heading in '## Goals' '## User stories'; do
  if grep -qx "$heading" "$SHARE_MD"; then
    pass "share-pr's body has $heading"
  else
    fail "share-pr's body has $heading"
  fi
done
if [ -f "$SUMMARY_REF" ] && line_has_all "$SUMMARY_REF" 'whole stack' 'Why:' \
    && line_has_all "$SUMMARY_REF" 'Goals' 'User stories' 'this PR only' 'Why:'; then
  pass "shared/pr-summary.md: the block covers the stack, Goals and user stories one PR"
else
  fail "shared/pr-summary.md: the block covers the stack, Goals and user stories one PR"
fi
if [ -f "$SUMMARY_REF" ] && line_has_all "$SUMMARY_REF" '1-3' 'one line' 'Why:'; then
  pass "shared/pr-summary.md holds Why and What to 1-3 one-line bullets"
else
  fail "shared/pr-summary.md holds Why and What to 1-3 one-line bullets"
fi
# A full refresh after a rebase must not reword a block the body already holds.
if [ -f "$SUMMARY_REF" ] && line_has_all "$SUMMARY_REF" 'full refresh included' 'start from the block' 'Why:'; then
  pass "shared/pr-summary.md keeps an existing block's wording on every update"
else
  fail "shared/pr-summary.md keeps an existing block's wording on every update"
fi
# An incremental update runs no hld-writer, so an old body's prose is the only
# record of the earlier work.
if [ -f "$SUMMARY_REF" ] && line_has_all "$SUMMARY_REF" 'older body' 'build the block from' 'Why:'; then
  pass "shared/pr-summary.md builds an older body's block from its own prose"
else
  fail "shared/pr-summary.md builds an older body's block from its own prose"
fi
# The file also holds the story rules, which apply when the block stays as is.
if line_has_all "$SHARE_MD" 'Before writing any body' 'shared/pr-summary.md' 'Why:'; then
  pass "share-pr reads shared/pr-summary.md before writing any body"
else
  fail "share-pr reads shared/pr-summary.md before writing any body"
fi
# A new PR has no URL until `gh pr create` returns, so the link needs an edit.
if [ -f "$SUMMARY_REF" ] && line_has_all "$SUMMARY_REF" 'gh pr create' 'gh pr edit' 'Why:'; then
  pass "shared/pr-summary.md adds a new PR's own link after gh pr create"
else
  fail "shared/pr-summary.md adds a new PR's own link after gh pr create"
fi

# --- gitmoji: one offline list, credited, read by both skills ----------------
GITMOJI="$REPO_ROOT/shared/gitmoji.md"
GITMOJI_LICENSE="$REPO_ROOT/shared/gitmoji.LICENSE"
MESSAGE_REF="$REPO_ROOT/skills/commit/references/commit-message.md"
SHARE_SKILL_MD="$REPO_ROOT/skills/share-pr/SKILL.md"
# Row: | `:code:` | emoji | meaning |
GITMOJI_ROW_RE='^\| `:[a-z0-9_-]+:` \| [^|]+ \| [^|]+ \|$'
# The count of the upstream list when it was copied. Why: a dropped row silently
# removes a choice; a refresh from upstream updates this number on purpose.
GITMOJI_COUNT_EXPECTED=75

gitmoji_count="$(grep -cE "$GITMOJI_ROW_RE" "$GITMOJI" 2>/dev/null || true)"
if [ "$gitmoji_count" = "$GITMOJI_COUNT_EXPECTED" ]; then
  pass "shared/gitmoji.md has $GITMOJI_COUNT_EXPECTED emoji rows"
else
  fail "shared/gitmoji.md has $GITMOJI_COUNT_EXPECTED emoji rows (found ${gitmoji_count:-none})"
fi
known_codes="$(grep -E "$GITMOJI_ROW_RE" "$GITMOJI" 2>/dev/null | cut -d'`' -f2 | sort)"
if [ -n "$known_codes" ] && [ -z "$(printf '%s\n' "$known_codes" | uniq -d)" ]; then
  pass "shared/gitmoji.md codes are unique"
else
  fail "shared/gitmoji.md codes are unique"
fi
# MIT needs the copyright and permission notices to travel with the copy.
if [ -f "$GITMOJI" ] && grep -qF 'https://gitmoji.dev' "$GITMOJI" && grep -qF 'gitmoji.LICENSE' "$GITMOJI" \
    && grep -qF 'Carlos Cuesta' "$GITMOJI_LICENSE" 2>/dev/null \
    && grep -qF 'Permission is hereby granted' "$GITMOJI_LICENSE" 2>/dev/null; then
  pass "shared/gitmoji.md credits gitmoji and ships its MIT licence"
else
  fail "shared/gitmoji.md credits gitmoji and ships its MIT licence"
fi
for name in commit share-pr; do
  if grep -qF '${CLAUDE_PLUGIN_ROOT}/shared/gitmoji.md' "$REPO_ROOT/skills/$name/SKILL.md"; then
    pass "skills/$name reads shared/gitmoji.md"
  else
    fail "skills/$name reads shared/gitmoji.md"
  fi
done

# Every shortcode written outside the list is one the list holds. Why: a second,
# hand-kept list is how ':rocket:' came to mean performance here and deploy upstream.
used_codes="$(grep -hoE ':[a-z0-9_+-]+:' "$MESSAGE_REF" "$REPO_ROOT"/skills/commit/SKILL.md \
  "$REPO_ROOT"/skills/share-pr/SKILL.md "$REPO_ROOT"/skills/writing-plans/SKILL.md \
  "$REPO_ROOT"/README.md 2>/dev/null | sort -u)"
unknown_codes="$(printf '%s\n' "$used_codes" | grep -v '^$' | grep -vxF -f <(printf '%s\n' "$known_codes") || true)"
if [ -n "$used_codes" ] && [ -n "$known_codes" ] && [ -z "$unknown_codes" ]; then
  pass "every shortcode used in skills and README is in shared/gitmoji.md"
else
  fail "every shortcode used in skills and README is in shared/gitmoji.md (unknown: $(printf '%s' "$unknown_codes" | tr '\n' ' '))"
fi

# A repo's written rules win; with none it is gitmoji, whatever past commits look
# like. Why: history records habit, not a decision, so it must not switch gitmoji off.
precedence="$(awk '/^## Precedence/{s=1; next} s && /^## /{exit} s' "$MESSAGE_REF" 2>/dev/null)"
if printf '%s\n' "$precedence" | grep -qE '^1\. .*commit-lint.*\.claude/castor/commit\.md.*CLAUDE\.md.*AGENTS\.md.*CONTRIBUTING\.md' \
    && printf '%s\n' "$precedence" | grep -qE '^2\. .*[Gg]itmoji' \
    && ! printf '%s\n' "$precedence" | grep -qE '^[0-9]+\. .*git log'; then
  pass "commit-message.md precedence: written rules, then gitmoji, never history"
else
  fail "commit-message.md precedence: written rules, then gitmoji, never history"
fi
if [ -f "$MESSAGE_REF" ] \
    && section_line_has_all "$MESSAGE_REF" '## Precedence' 'git log' 'never changes the format' 'Why:'; then
  pass "commit-message.md says history never changes the format"
else
  fail "commit-message.md says history never changes the format"
fi

# The command that finds written rules is run, not read. Why: a rules file it
# misses is silently overridden by gitmoji.
find_rules="$(printf '%s\n' "$precedence" | awk '/^```bash/{b=1; next} b && /^```/{exit} b')"
rules_repo="$(mktemp -d)"
git init -q "$rules_repo"
mkdir -p "$rules_repo/.claude/castor" "$rules_repo/.github" "$rules_repo/.husky" \
  "$rules_repo/sub" "$rules_repo/node_modules/dep"
RULE_FILES=".claude/castor/commit.md CLAUDE.md AGENTS.md .github/CONTRIBUTING.md
commitlint.config.js .commitlintrc.json .husky/commit-msg .gitlint .czrc"
for f in $RULE_FILES; do : >"$rules_repo/$f"; done
printf '{"commitlint": {}}\n' >"$rules_repo/package.json"
printf 'repos: [conventional-pre-commit]\n' >"$rules_repo/.pre-commit-config.yaml"
: >"$rules_repo/node_modules/dep/CONTRIBUTING.md"
# Run from a subdirectory: rules live at the repo root, wherever the caller is.
found="$(cd "$rules_repo/sub" && eval "$find_rules" 2>/dev/null)"
missed=""
for f in $RULE_FILES package.json .pre-commit-config.yaml; do
  printf '%s\n' "$found" | grep -qE "/${f//./\\.}\$" || missed="$missed $f"
done
if [ -n "$find_rules" ] && [ -z "$missed" ]; then
  pass "commit-message.md's command finds every written-rule file"
else
  fail "commit-message.md's command finds every written-rule file (missed:${missed:- no command})"
fi
if [ -n "$found" ] && ! printf '%s\n' "$found" | grep -q 'node_modules'; then
  pass "commit-message.md's command skips dependencies"
else
  fail "commit-message.md's command skips dependencies"
fi
rm -rf "$rules_repo"
# Each skill that writes a title names the search itself. Why: a trial read the
# reference and went straight to the message without searching.
for name in commit share-pr; do
  if line_has_all "$REPO_ROOT/skills/$name/SKILL.md" 'commit-message.md' 'written-rules search' 'own command' 'Why:'; then
    pass "skills/$name says to run the written-rules search"
  else
    fail "skills/$name says to run the written-rules search"
  fi
done
if [ -f "$SHARE_SKILL_MD" ] \
    && line_has_all "$SHARE_SKILL_MD" 'Reuse the commit subject' 'already in that format'; then
  pass "share-pr reuses a lone commit's subject only when it is in the format"
else
  fail "share-pr reuses a lone commit's subject only when it is in the format"
fi
if [ -f "$MESSAGE_REF" ] \
    && section_line_has_all "$MESSAGE_REF" '## Choosing the emoji' 'PR title' 'main purpose'; then
  pass "commit-message.md says a PR title's emoji follows the PR's main purpose"
else
  fail "commit-message.md says a PR title's emoji follows the PR's main purpose"
fi

# --- commit: the message file is written first, and a failed write stops ------
# Why: the Write tool refuses a file it has not read, so a file mktemp creates
# up front makes the write fail; a trial then ran `git commit` anyway, and
# commit-and-share-pr would push whatever that commit held.
COMMIT_SKILL="$REPO_ROOT/skills/commit/SKILL.md"
if [ -f "$COMMIT_SKILL" ] \
    && line_has_all "$COMMIT_SKILL" 'Commit from a file' '`mktemp -d`' '<dir>/message'; then
  pass "commit writes its message to a new file inside a mktemp -d directory"
else
  fail "commit writes its message to a new file inside a mktemp -d directory"
fi
if [ -f "$COMMIT_SKILL" ] \
    && line_has_all "$COMMIT_SKILL" 'If the Write fails' 'do not run `git commit`' 'Why:'; then
  pass "commit does not run git commit when writing the message fails"
else
  fail "commit does not run git commit when writing the message fails"
fi

# share-pr writes its title and body the same way. Why: after a failed write,
# `gh` would open or edit the PR with a missing title or description.
SHARE_SKILL="$REPO_ROOT/skills/share-pr/SKILL.md"
if [ -f "$SHARE_SKILL" ] \
    && line_has_all "$SHARE_SKILL" '`mktemp -d`' '<dir>/title' '<dir>/body.md'; then
  pass "share-pr writes its title and body to new files inside a mktemp -d directory"
else
  fail "share-pr writes its title and body to new files inside a mktemp -d directory"
fi
if [ -f "$SHARE_SKILL" ] \
    && line_has_all "$SHARE_SKILL" 'If either Write fails' 'do not run `gh pr create` or `gh pr edit`' 'Why:'; then
  pass "share-pr does not run gh when writing the title or body fails"
else
  fail "share-pr does not run gh when writing the title or body fails"
fi

# --- background chores: the agent, the handoff doc, the skill pointer -----
# docs/castor/specs/2026-12-28-background-chores-design.md. The feature is prose,
# so no test runs it. Why: these checks are all that stops a later edit from
# silently dropping a safety line.
CHORE_AGENT="$AGENTS_DIR/chore-runner.md"
CHORE_DOC="$REPO_ROOT/shared/background-chore.md"

# Why: without `background: true` the chore blocks the main thread.
if [ -f "$CHORE_AGENT" ] \
    && frontmatter_of "$CHORE_AGENT" | grep -qE '^background:[ ]*true[ ]*$'; then
  pass "agents/chore-runner.md frontmatter has background: true"
else
  fail "agents/chore-runner.md frontmatter has background: true"
fi

# WRITE_AGENTS accepts Write or Edit, so Edit is ruled out here. Why: the chore
# writes message files and must never change a source file.
chore_tools=""
[ -f "$CHORE_AGENT" ] && chore_tools="$(fm_value "$(frontmatter_of "$CHORE_AGENT")" tools)"
if [ -n "$chore_tools" ] \
    && ! printf '%s' "$chore_tools" | grep -qE '(^|[^A-Za-z])Edit([^A-Za-z]|$)'; then
  pass "agents/chore-runner.md tools does not include Edit"
else
  fail "agents/chore-runner.md tools does not include Edit (tools: ${chore_tools:-none})"
fi

# Why: nobody watches a background agent's calls, so a denial must end the chore.
if [ -f "$CHORE_AGENT" ] \
    && line_has_all "$CHORE_AGENT" 'denied, rejected or unanswered' 'BLOCKED' 'Why:'; then
  pass "agents/chore-runner.md ends a denied permission as BLOCKED"
else
  fail "agents/chore-runner.md ends a denied permission as BLOCKED"
fi

# Why: without the frozen check the commit can hold content staged after dispatch.
# `Frozen check` is a token because the retry check line holds the other four too, so
# without it that line covers for a deleted frozen check.
if [ -f "$CHORE_AGENT" ] \
    && line_has_all "$CHORE_AGENT" 'Frozen check' 'git branch --show-current' \
         'git rev-parse HEAD' 'git write-tree' 'Why:'; then
  pass "agents/chore-runner.md has the frozen check of branch, HEAD and tree"
else
  fail "agents/chore-runner.md has the frozen check of branch, HEAD and tree"
fi

# Why: a source change made to get past a hook is one the user never saw.
if [ -f "$CHORE_AGENT" ] \
    && line_has_all "$CHORE_AGENT" 'Never edit a source file' 'Why:'; then
  pass "agents/chore-runner.md says never to edit a source file"
else
  fail "agents/chore-runner.md says never to edit a source file"
fi

for heading in '## Before dispatch' '## Brief' '## While a chore runs' '## When it returns'; do
  if [ -f "$CHORE_DOC" ] && grep -qxF "$heading" "$CHORE_DOC"; then
    pass "shared/background-chore.md has the '$heading' heading"
  else
    fail "shared/background-chore.md has the '$heading' heading"
  fi
done

# The hold rules. Why: the chore commits in the live worktree, so a stage, commit,
# switch or file change by the main thread changes what the chore works on.
if [ -f "$CHORE_DOC" ] \
    && section_line_has_all "$CHORE_DOC" '## While a chore runs' \
         'does not stage, commit or switch branches'; then
  pass "shared/background-chore.md holds staging, commits and branch switches while a chore runs"
else
  fail "shared/background-chore.md holds staging, commits and branch switches while a chore runs"
fi
if [ -f "$CHORE_DOC" ] \
    && section_line_has_all "$CHORE_DOC" '## While a chore runs' \
         'does not change files in this worktree' 'Why:'; then
  pass "shared/background-chore.md holds file changes in this worktree while a commit runs"
else
  fail "shared/background-chore.md holds file changes in this worktree while a commit runs"
fi
if [ -f "$CHORE_DOC" ] \
    && section_line_has_all "$CHORE_DOC" '## While a chore runs' 'edit other worktrees'; then
  pass "shared/background-chore.md leaves other worktrees editable"
else
  fail "shared/background-chore.md leaves other worktrees editable"
fi

# Why: the agent returns NEEDS_INPUT without `asked`, and checks the index against `tree`.
# `asked: "` pins the template line; the prose below it also says `asked:`.
# Why for the rest: without `do=` the agent does nothing, without `branch=` and
# `head=` it has nothing to check the worktree against, without `base=` the PR has
# no target, and without `prev=` an update cannot tell which commits are new.
for token in 'asked: "' 'tree=' 'do=' 'branch=' 'head=' 'base=' 'prev='; do
  if [ -f "$CHORE_DOC" ] && section_line_has_all "$CHORE_DOC" '## Brief' "$token"; then
    pass "shared/background-chore.md ## Brief holds $token"
  else
    fail "shared/background-chore.md ## Brief holds $token"
  fi
done

# Each pointer must sit above its skill's steps. Why: a model that reaches the steps
# first runs them in the main thread. The heading is required, so a renamed heading
# cannot turn this into a whole-file search.
for pair in 'commit:## Steps' 'share-pr:## 1. Preconditions'; do
  name="${pair%%:*}"
  heading="${pair#*:}"
  skill_md="$REPO_ROOT/skills/$name/SKILL.md"
  if [ -f "$skill_md" ] && grep -qxF "$heading" "$skill_md" \
      && line_has_all <(awk -v heading="$heading" '$0 == heading { exit } { print }' "$skill_md") \
           'shared/background-chore.md' 'castor:chore-runner'; then
    pass "skills/$name points to shared/background-chore.md and castor:chore-runner above $heading"
  else
    fail "skills/$name points to shared/background-chore.md and castor:chore-runner above $heading"
  fi
done

# --- background chores: safety lines ----------------------------------------
# One check per line, each anchored on words only that line holds, so another line
# cannot cover for a deleted one.

# has_line <file> <line>: the file holds exactly this line.
has_line() {
  grep -qxF -- "$2" "$1"
}

# line_starts <file> <prefix>: some line of the file starts with <prefix>.
line_starts() {
  awk -v prefix="$2" 'index($0, prefix) == 1 { found = 1; exit }
    END { exit found ? 0 : 1 }' "$1"
}

# Why: a hook can rewrite files, `git add` them and exit 0, and without this bullet
# nothing looks at what the commit holds.
check 'agents/chore-runner.md compares every successful commit with the frozen tree' \
  line_has_all "$CHORE_AGENT" 'After any successful `git commit`' \
  'compare the commit with the brief' 'Why:'
# Why: without the verdict, a commit holding more than the user asked for reads as
# DONE and the next step pushes it.
check 'agents/chore-runner.md returns FAILED for a commit holding more than was frozen' \
  line_has_all "$CHORE_AGENT" 'Any file outside `staged`' 'one in `dirty0`' '`FAILED`' 'Why:'
# Why: a reset or amend run unwatched can destroy work the user wants to keep.
check 'agents/chore-runner.md never undoes a commit' \
  line_has_all "$CHORE_AGENT" 'Never undo the commit' 'no `reset`' 'no `--amend`' 'Why:'
# Why: an open retry loop commits changes the user has not seen.
check 'agents/chore-runner.md retries a rejected commit once only' \
  line_has_all "$CHORE_AGENT" 'once more' 'Rejected again: `FAILED`' 'Why:'
# Why: without the retry check the second commit can take in content that was never
# frozen.
check 'agents/chore-runner.md checks branch, HEAD and index before the retry' \
  line_has_all "$CHORE_AGENT" '**Retry check:**' 'git rev-parse HEAD' \
  'tree comparison against the index' 'only the rewritten staged files' 'Why:'
# Why: a hook can rewrite a file, `git add` it and then fail, and the user's next
# commit would hold content they never saw.
check 'agents/chore-runner.md names files changed in the index before a FAILED' \
  line_has_all "$CHORE_AGENT" 'Before returning any `FAILED`' \
  'run the tree comparison against the index' 'changed in the index' 'Why:'
# Why: a second push from the chore goes around the user's view of the first.
check 'agents/chore-runner.md never pushes in the share-pr chore' \
  line_has_all "$CHORE_AGENT" 'Section 3' 'Never push' 'Why:'
# Why: a commit or branch switch during the chore would put the wrong title and
# body on a PR; "first" keeps the check from stopping the edit that adds the link.
check 'agents/chore-runner.md checks branch and HEAD before the first gh write' \
  line_has_all "$CHORE_AGENT" 'Frozen check for the PR' \
  'just before the first `gh pr create` or `gh pr edit`' '`FAILED` with no `gh` write' 'Why:'
# Why: each of these changes the index or the working tree, which are the user's.
check 'agents/chore-runner.md bans add, unstage, restore, checkout, stash and reset' \
  line_has_all "$CHORE_AGENT" 'Never `git add` except to re-add the staged files a hook rewrote' \
  'never unstage' '`git restore`' '`checkout`' '`stash`' '`reset`' 'Why:'
# Why: a kill during a slow post-commit hook leaves the commit behind, and a retry
# or a "none" report would be wrong.
check 'agents/chore-runner.md reads HEAD after a failed or killed commit' \
  line_has_all "$CHORE_AGENT" 'exits non-zero or is killed' 'git rev-parse HEAD' \
  'the commit exists' 'make no retry' '`FAILED`' 'Why:'
# Why: a hook killed mid-run can leave the user's unstaged changes only in its
# stash patch, and unnamed they look lost.
check 'agents/chore-runner.md names dirty0 files that lost their unstaged changes' \
  line_has_all "$CHORE_AGENT" 'each file in `dirty0`' 'no longer lists' 'stash patch path' 'Why:'
# Why: a diff that failed prints no names, which reads as a match.
check 'agents/chore-runner.md treats a failed tree comparison as FAILED' \
  line_has_all "$CHORE_AGENT" '**tree comparison**' \
  'A non-zero exit or a `fatal:` line is `FAILED`' 'Why:'
# Why: a PR the chore wrote to and then failed on would otherwise go unreported.
check 'agents/chore-runner.md names the commit and the PR whatever the status' \
  line_has_all "$CHORE_AGENT" '`commit:` names the commit' \
  '`pr:` the PR whenever this chore wrote to it' 'whatever the status' 'Why:'

# Why: both skills return at dispatch, so a next step run before DONE stops on the
# dirty tree or races the commit.
check 'shared/background-chore.md goes on only after DONE and relays otherwise' \
  line_has_all "$CHORE_DOC" 'go on only after `DONE`' 'relay it and stop' 'Why:'
# Why: a summary drops the exact command the user needs to finish by hand.
check 'shared/background-chore.md relays a failed result block unedited' \
  line_has_all "$CHORE_DOC" '`FAILED`, `BLOCKED` or `NEEDS_INPUT`' 'unedited' 'Why:'
# Why: the denial is the user's gate, and another form of the command goes around it.
check 'shared/background-chore.md never runs a blocked command in the main thread' \
  line_has_all "$CHORE_DOC" 'Never run a blocked command yourself' 'Why:'
# Why: a chore dispatched after a failed push would open a PR for commits the remote
# does not have.
check 'shared/background-chore.md dispatches no chore after a failed or denied push' \
  line_has_all "$CHORE_DOC" 'If the push is denied or exits non-zero' 'no chore' 'Why:'
# Why: a force-push destroys commits on the remote.
check 'shared/background-chore.md never force-pushes' \
  line_has_all "$CHORE_DOC" 'Never force-push' 'Why:'
# Why: a completion notice with no result block reads as success.
check 'shared/background-chore.md treats a missing ## Status: block as a failure' \
  line_has_all "$CHORE_DOC" 'No `## Status:` block' 'is a failure' 'run no next step' 'Why:'
# Why: a failed `git status` prints no files, which reads as nothing to commit.
check 'shared/background-chore.md stops on a failed git status' \
  line_has_all "$CHORE_DOC" 'git status --porcelain' \
  'On a non-zero exit, stop and show its stderr' 'Why:'
# Why: after a failed PR chore only a full refresh picks up its unreported commits.
check 'shared/background-chore.md sends prev=none after a PR chore that did not end DONE' \
  line_has_all "$CHORE_DOC" 'send `prev=none`' 'Why:'
# Why: the push, its failure and the deferred edits are all ruled under this heading.
check "shared/background-chore.md has the '### A pull request' heading" \
  has_line "$CHORE_DOC" '### A pull request'
# Why: the chore skips the branch guard, so without this line it runs nowhere and a
# chore can commit on the base branch.
check 'shared/background-chore.md ## Before dispatch runs the castor:commit branch guard' \
  section_line_has_all "$CHORE_DOC" '## Before dispatch' '`castor:commit` step 2' 'branch guard'
# Why: castor:commit returns at dispatch, so share-pr would start before the commit
# exists.
check "commit-and-share-pr waits for the chore's report before the next step" \
  line_has_all "$COMBO" "Wait for the chore's report before the next step" 'Why:'

# The pointer's exceptions. Why: without them the chore, which runs these same
# skills, would be told to hand off again, and a `path=` commit would go to a chore
# that only works in this worktree.
check 'skills/commit/SKILL.md runs its own steps in the chore and when path= is given' \
  line_has_all "$REPO_ROOT/skills/commit/SKILL.md" \
  'follow it instead of the steps below' '`path=` is given' 'Run the steps here'
# Why: without this the main thread runs the sections itself.
check 'skills/share-pr/SKILL.md says to follow the handoff doc instead of its steps' \
  line_has_all "$SHARE_SKILL" 'follow it instead of the steps below'

# Why: chore-runner and background-chore.md cite these steps and sections by
# number, so a renumbering makes them skip or replace the wrong one.
for prefix in '1. **Recon' '2. **Branch guard' '3. **Review the diff' '4. **Stage' \
    '5. **Message' '6. **Commit from a file' '7. **Ledger'; do
  check "skills/commit/SKILL.md has a step starting '$prefix'" \
    line_starts "$COMMIT_SKILL" "$prefix"
done
for prefix in '## 1. Preconditions' '## 2. Detect' '## 3. Push' '## 4. Create' '## 5. Update'; do
  check "skills/share-pr/SKILL.md has a heading starting '$prefix'" \
    line_starts "$SHARE_SKILL" "$prefix"
done

# Why: the PR chore maps the range while the user keeps editing, so a read of the
# working tree puts calls in the LLD that the PR does not hold.
check "agents/lld-writer.md map mode reads at the range's end commit, never the working tree" \
  section_line_has_all "$LLD_WRITER" '### Map mode' "range's end commit \`<B>\`" \
  'git show <B>:<path>' 'never from the working tree' 'Why:'
# Why: a full refresh would otherwise replace a good section on a live PR with a
# failure line.
check 'skills/share-pr/SKILL.md keeps the existing section on an update when a writer fails' \
  line_has_all "$SHARE_SKILL" 'A writer returned BLOCKED' \
  'On an update, keep the section the PR body already has' 'report it as not refreshed' 'Why:'

# --- skill snippets run the same in bash and zsh ----------------------------
# A skill's snippet runs in the user's own shell. Why: zsh ties `path` to PATH,
# so `w=${path:-.}` gave git every PATH entry as its folder, and `path=...`
# left the next line unable to find git.

# snippet_with <file> <text>: the first ```bash block that contains <text>.
snippet_with() {
  awk -v want="$2" '
    /^[[:space:]]*```bash$/ { b=1; block=""; next }
    b && /^[[:space:]]*```$/ { b=0; if (index(block, want)) { printf "%s", block; exit } next }
    b { block = block $0 "\n" }' "$1"
}

# new_repo <dir> <branch>: one commit on <branch> and one untracked <branch>.txt.
new_repo() {
  git init -q "$1"
  git -C "$1" symbolic-ref HEAD "refs/heads/$2"
  git -C "$1" -c user.name=test -c user.email=test@example.invalid -c core.hooksPath=/dev/null \
    commit -q --no-verify --no-gpg-sign --allow-empty -m init
  echo "$2 content" >"$1/$2.txt"
}

recon="$(snippet_with "$COMMIT_SKILL" 'rev-parse --abbrev-ref HEAD')"
worktree_add="$(snippet_with "$REPO_ROOT/skills/using-git-worktrees/SKILL.md" 'git worktree add')"
# The line the skill says to put first when a path was given; the run below uses it.
if line_has_all "$COMMIT_SKILL" 'Recon in one call' "worktree='<path>'"; then
  pass "commit says how to hand its recon snippet the path"
else
  fail "commit says how to hand its recon snippet the path"
fi

snippets="$(mktemp -d)"
new_repo "$snippets/here" here-branch
new_repo "$snippets/other dir" other-branch
for shell in "bash --norc" "zsh -f"; do
  sh_name="${shell%% *}"
  if ! command -v "$sh_name" >/dev/null 2>&1; then
    echo "  [SKIP] skill snippets in $sh_name: not installed"
    continue
  fi

  for case_name in without with; do
    if [ "$case_name" = with ]; then
      script="worktree='$snippets/other dir'"$'\n'"$recon"
      want=other-branch
    else
      script="$recon"
      want=here-branch
    fi
    out="$(cd "$snippets/here" && env -u worktree $shell -c "$script" 2>"$snippets/err")"
    if [ -n "$recon" ] && [ ! -s "$snippets/err" ] \
        && [ "$(printf '%s\n' "$out" | head -n 1)" = "$want" ] \
        && printf '%s\n' "$out" | grep -qF "=== $want.txt (" \
        && printf '%s\n' "$out" | grep -qF "$want content"; then
      pass "commit recon in $sh_name reads the right repo $case_name a path"
    else
      fail "commit recon in $sh_name reads the right repo $case_name a path"
      { printf '%s\n' "$out" | head -n 3; head -n 3 "$snippets/err"; } | cut -c1-160 | sed 's/^/    /'
    fi
  done

  new_repo "$snippets/wt-$sh_name" main
  script="LOCATION=.worktrees; BRANCH_NAME=feature"$'\n'"$worktree_add"$'\n'"git rev-parse --abbrev-ref HEAD"
  out="$(cd "$snippets/wt-$sh_name" && $shell -c "$script" 2>"$snippets/err")"
  if [ -n "$worktree_add" ] && [ "$(printf '%s\n' "$out" | tail -n 1)" = feature ]; then
    pass "using-git-worktrees snippet in $sh_name creates the worktree and can still run git"
  else
    fail "using-git-worktrees snippet in $sh_name creates the worktree and can still run git"
    head -n 3 "$snippets/err" | cut -c1-160 | sed 's/^/    /'
  fi
done
rm -rf "$snippets"

# --- chore-runner snippets, run in a real repo ------------------------------
# These three snippets are the chore's only guard on what a commit holds. Why: a
# snippet that lists or hashes nothing reads as "no hook rewrite".

# chore_git <args...>: git in the fixture repo, with no hooks or signing.
chore_git() {
  git -C "$chore_repo" -c user.name=test -c user.email=test@example.invalid \
    -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"
}

# chore_run <script>: runs the script in $shell from a subdirectory of the fixture.
# Sets RUN_RAW (stdout), RUN_OUT (stdout C-sorted), RUN_ERR and RUN_RC. Why a
# subdirectory: the names are relative to the root, so a snippet must move there
# itself.
chore_run() {
  RUN_RAW="$(cd "$chore_repo/sub" && $shell -c "$1" 2>"$chore_tmp/err")"
  RUN_RC=$?
  RUN_OUT="$(printf '%s\n' "$RUN_RAW" | LC_ALL=C sort)"
  RUN_ERR="$(cat "$chore_tmp/err")"
}

# lines <line...>: the arguments C-sorted, one a line, to compare with RUN_OUT.
lines() {
  printf '%s\n' "$@" | LC_ALL=C sort
}

# rewritten <before> <after>: the file names whose fingerprint line is new.
rewritten() {
  LC_ALL=C comm -13 <(printf '%s\n' "$1") <(printf '%s\n' "$2") | cut -d' ' -f2- | LC_ALL=C sort
}

# same <label> <want> <got>: pass when equal, else show what was got.
same() {
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1"
    { printf 'want: %s\n' "$(printf '%s' "$2" | tr '\n' '|')"
      printf 'got:  %s\n' "$(printf '%s' "$3" | tr '\n' '|')"
      printf '%s\n' "$RUN_ERR" | head -3; } | cut -c1-200 | sed 's/^/    /'
  fi
}

record_snippet="$(snippet_with "$CHORE_AGENT" '# dirty0')"
fingerprint_snippet="$(snippet_with "$CHORE_AGENT" 'git hash-object')"
compare_snippet="$(snippet_with "$CHORE_AGENT" "'<tree>' HEAD")"
# Why: an empty snippet prints nothing, which the "matching commit" case expects.
check 'agents/chore-runner.md has the record, fingerprint and tree comparison snippets' \
  test -n "$record_snippet" -a -n "$fingerprint_snippet" -a -n "$compare_snippet"

# Why: the user's own config (rename detection, hooks) must not change the result.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
for shell in "bash --norc" "zsh -f"; do
  sh_name="${shell%% *}"
  if ! command -v "$sh_name" >/dev/null 2>&1; then
    echo "  [SKIP] chore-runner snippets in $sh_name: not installed"
    continue
  fi

  chore_tmp="$(mktemp -d)"
  chore_repo="$chore_tmp/repo"
  new_repo "$chore_repo" chore
  mkdir "$chore_repo/sub"
  : >"$chore_repo/sub/keep"
  for f in 'a b.txt' '[id]' 'i' 'tc.txt' 'old.txt'; do
    printf '%s v1\n' "$f" >"$chore_repo/$f"
  done
  # A textconv driver that prints nothing for every file.
  printf 'tc.txt diff=blank\n' >"$chore_repo/.gitattributes"
  chore_git config diff.blank.textconv true
  chore_git add -A
  chore_git commit -qm base

  # Staged: three edits and a rename. Unstaged on top: a staged file and `i`.
  for f in 'a b.txt' '[id]' 'tc.txt'; do
    echo staged >>"$chore_repo/$f"
    chore_git --literal-pathspecs add -- "$f"
  done
  chore_git mv old.txt new.txt
  echo unstaged >>"$chore_repo/a b.txt"
  echo unstaged >>"$chore_repo/i"

  chore_run "$record_snippet"
  # Why: a wrong list turns a hook rewrite of unfrozen content into DONE.
  same "chore-runner record snippet in $sh_name lists the staged files" \
    "$(lines '[id]' 'a b.txt' new.txt tc.txt)" \
    "$(printf '%s\n' "$RUN_RAW" | awk '/^# staged$/{s=1; next} /^# dirty0$/{s=0} s' | LC_ALL=C sort)"
  # Why: a dirty file left out of dirty0 is re-added by the retry, unfrozen
  # changes and all.
  same "chore-runner record snippet in $sh_name lists the already dirty files" \
    "$(lines 'a b.txt' i)" \
    "$(printf '%s\n' "$RUN_RAW" | awk '/^# dirty0$/{d=1; next} d' | LC_ALL=C sort)"

  chore_run "$fingerprint_snippet"
  fp="$RUN_OUT"
  # Why: a staged file left out of the fingerprint can be rewritten unnoticed.
  same "chore-runner fingerprint in $sh_name has one line per staged file" \
    "$(lines '[id]' 'a b.txt' new.txt tc.txt)" \
    "$(printf '%s\n' "$fp" | cut -d' ' -f2- | LC_ALL=C sort)"

  # Why: a file already dirty stays in `git diff --name-only` when a hook rewrites
  # it, so only the hash shows the change, and the retry would re-add it.
  echo rewritten >>"$chore_repo/a b.txt"
  chore_run "$fingerprint_snippet"
  same "chore-runner fingerprint in $sh_name changes only for a rewritten, already dirty file" \
    'a b.txt' "$(rewritten "$fp" "$RUN_OUT")"
  fp="$RUN_OUT"

  # Why: read as a glob, `[id]` also matches `i`, which was never staged.
  echo rewritten >>"$chore_repo/i"
  chore_run "$fingerprint_snippet"
  same "chore-runner fingerprint in $sh_name ignores a change to i beside a staged [id]" \
    "$fp" "$RUN_OUT"
  fp="$RUN_OUT"

  # Why: an empty textconv driver hides the rewrite without --no-textconv.
  echo rewritten >>"$chore_repo/tc.txt"
  chore_run "$fingerprint_snippet"
  same "chore-runner fingerprint in $sh_name sees a rewrite behind an empty textconv driver" \
    'tc.txt' "$(rewritten "$fp" "$RUN_OUT")"

  tree="$(chore_git write-tree)"
  compare="${compare_snippet//<tree>/$tree}"
  chore_git commit -qm frozen
  chore_run "$compare"
  # Why: output for a matching commit would fail every good chore.
  same "chore-runner tree comparison in $sh_name prints nothing for a matching commit" \
    '0:' "$RUN_RC:$RUN_OUT"

  chore_git mv tc.txt moved.txt
  chore_git commit -qm moved
  chore_run "$compare"
  # Why: a hidden old name lets a commit drop a file the user never staged.
  same "chore-runner tree comparison in $sh_name lists both names of a moved file" \
    "$(lines moved.txt tc.txt)" "$RUN_OUT"

  # The index form, as the prose says to write it. Why: the retry check and the
  # FAILED report both rest on it.
  write_tree='"$(git write-tree)"'
  compare_index="${compare_snippet/ HEAD / $write_tree }"
  compare_index="${compare_index//<tree>/$(chore_git write-tree)}"
  chore_git add -- i
  chore_run "$compare_index"
  same "chore-runner tree comparison in $sh_name against the index lists what was added" \
    '0:i' "$RUN_RC:$RUN_OUT"

  # Why: a diff that failed prints no names, which reads as a match.
  chore_run "${compare_snippet//<tree>/0123456789012345678901234567890123456789}"
  if [ -n "$compare_snippet" ] && [ "$RUN_RC" -ne 0 ]; then
    pass "chore-runner tree comparison in $sh_name exits non-zero for a bad tree id"
  else
    fail "chore-runner tree comparison in $sh_name exits non-zero for a bad tree id (rc=$RUN_RC)"
  fi
  rm -rf "$chore_tmp"
done
unset GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM

# Why: the retry check and the FAILED report name the index form instead of
# spelling a command, so without this sentence they have none to run.
check 'agents/chore-runner.md says how to compare the index instead of HEAD' \
  line_has_all "$CHORE_AGENT" 'To compare the index instead' \
  '"$(git write-tree)"' 'in place of `HEAD`'

# --- absence checks: every path the Phase 7 cut deletes stays deleted ----
# docs/castor/specs/2026-12-01-phases-4-7.md `### 4.11 Phase 7 keep/delete` marks each of these delete.
for rel in \
    tests/claude-code/test-executing-plans-scripts.sh \
    skills/executing-plans \
    skills/dispatching-parallel-agents \
    skills/using-castor/references/codex-tools.md \
    skills/using-castor/references/gemini-tools.md \
    skills/using-castor/references/pi-tools.md \
    skills/using-castor/references/antigravity-tools.md \
    skills/using-castor/references/hermes-tools.md \
    skills/using-castor/references/muse-tools.md; do
  if [ ! -e "$REPO_ROOT/$rel" ]; then
    pass "$rel is deleted"
  else
    fail "$rel is deleted"
  fi
done

# --- rename: the bootstrap skill is using-castor, not using-superpowers ----
# docs/castor/specs/2026-12-08-rename-using-castor.md R1. Why: `castor:<name>` is the
# identity a user sees, and a stale skills/using-superpowers directory would ship a
# second bootstrap skill under the old name. using-castor is not in SKILLS because
# its body stays upstream text, so only its name and the old path are checked here.
if [ ! -e "$REPO_ROOT/skills/using-superpowers" ]; then
  pass "skills/using-superpowers does not exist"
else
  fail "skills/using-superpowers does not exist"
fi
USING_CASTOR_MD="$REPO_ROOT/skills/using-castor/SKILL.md"
if [ -f "$USING_CASTOR_MD" ] \
    && frontmatter_of "$USING_CASTOR_MD" | grep -q '^name: using-castor$'; then
  pass "skills/using-castor/SKILL.md frontmatter name is using-castor"
else
  fail "skills/using-castor/SKILL.md frontmatter name is using-castor"
fi

# --- output folder: new specs and plans go to docs/castor ------------------
# Files from before the rename stay in docs/superpowers, so each skill that saves
# or opens one must also say to look there. Why: a session that only knows the new
# folder reports an existing plan as missing.
for pair in brainstorming:specs writing-plans:plans subagent-driven-development:plans; do
  skill="${pair%%:*}"
  md="$REPO_ROOT/skills/$skill/SKILL.md"
  if grep -qF "docs/castor/${pair##*:}/" "$md"; then
    pass "$skill names docs/castor/${pair##*:}/"
  else
    fail "$skill names docs/castor/${pair##*:}/"
  fi
  if [ "$(grep -cF 'docs/superpowers' "$md")" -eq 1 ] && line_has_all "$md" 'docs/superpowers/' 'too' 'Why:'; then
    pass "$skill mentions docs/superpowers once, as a second place to look"
  else
    fail "$skill mentions docs/superpowers once, as a second place to look"
  fi
done
stray="$(cd "$REPO_ROOT" && grep -rlF 'docs/superpowers' skills agents shared hooks \
  | grep -vE '^skills/(brainstorming|writing-plans|subagent-driven-development)/SKILL.md$' || true)"
if [ -z "$stray" ]; then
  pass "no other shipped file names docs/superpowers"
else
  fail "no other shipped file names docs/superpowers (found: $stray)"
fi

# --- bad-plan fixture: the Slice 2 Try-it needs it to trigger findings -----
# Not under skills/ or agents/, so check 10 does not scan it; leak-check it here.
if [ -f "$FIXTURE" ]; then
  pass "tests/castor/fixtures/bad-plan.md exists"
  if grep -q 'TODO stub for now' "$FIXTURE" && grep -q '^## Slice 1' "$FIXTURE" && grep -q '^## Slice 2' "$FIXTURE"; then
    pass "bad-plan fixture has the unowned stub and two slices"
  else
    fail "bad-plan fixture has the unowned stub and two slices"
  fi
  leak_check "no /Users/, /home/ or email address in the bad-plan fixture" "$FIXTURE"
else
  fail "tests/castor/fixtures/bad-plan.md exists"
fi

# --- the commit path runs no repo checks ------------------------------------
# Castor orchestrates; the repo's git hooks decide what runs and when. Why: a check
# step that creeps back runs the repo's checks twice, or when the repo did not ask.
commit_path=()
for rel in skills/commit/SKILL.md skills/share-pr/SKILL.md agents/chore-runner.md \
    shared/background-chore.md skills/commit-and-share-pr/SKILL.md \
    skills/castor-init/SKILL.md skills/improve-agents/SKILL.md; do
  commit_path+=("$REPO_ROOT/$rel")
done
# A leading hyphen is excluded: `--no-verify` and `rev-parse --verify` are git flags.
absent_check "the commit path has no verify step or key" \
  '(^|[^-A-Za-z])verify([^A-Za-z]|$)' "${commit_path[@]}"
# Why: without this line a CLAUDE.md command block or verification-before-completion
# pulls the model back to running checks before it commits.
if line_has_all "$COMMIT_SKILL" 'Run no test, lint or type-check command of your own' \
     'git hooks' 'Why:'; then
  pass "commit leaves tests, lint and type checks to git hooks"
else
  fail "commit leaves tests, lint and type checks to git hooks"
fi

# Why: the same for merge and PR. A suite run before the menu or after the merge is
# a gate the repo did not choose.
FINISH_SKILL="$REPO_ROOT/skills/finishing-a-development-branch/SKILL.md"
absent_check "finishing-a-development-branch gates nothing on a test run" \
  'full test suite|run the suite|verify tests|tests (pass|fail)|<test command>' "$FINISH_SKILL"
# Why: the denylist only catches known wordings, and without the rule upstream's
# test gate comes back reworded on a merge.
check 'finishing-a-development-branch says to run no tests or checks to gate a merge or a push' \
  line_has_all "$FINISH_SKILL" 'run no tests or checks to gate a merge or a push'
# Why: commit and share-pr run no checks, so this skill must not ask for them there.
absent_check "verification-before-completion does not claim the commit or PR path" \
  'commit|push|PR creation|creating PRs' \
  "$REPO_ROOT/skills/verification-before-completion/SKILL.md"

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
