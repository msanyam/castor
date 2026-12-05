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

SKILLS="implement-feature spec-review castor-init worktree code-review commit share-pr pr-review resolve-pr-comments improve-agents"
# Skills only the human invokes; each must set disable-model-invocation: true.
# Why: D7, so a model never runs a skill that writes the manifest or creates worktrees on its own.
USER_ONLY_SKILLS="castor-init worktree code-review pr-review improve-agents"
FIXTURE="$SCRIPT_DIR/fixtures/bad-plan.md"

SKILL_BYTES_MAX=9216
DESCRIPTION_CHARS_MAX=1024
AGENT_BYTES_MAX=16384
# Agents allowed Write/Edit (WRITE_AGENTS) or Agent (ORCHESTRATORS); every other
# agent must have neither. Why: a reviewer that can edit or spawn can change what
# it judges.
WRITE_AGENTS="test-writer code-writer agents-improver"
ORCHESTRATORS="work-manager code-reviewer agents-improver"
# Agents that must name their own convention file within the first 20 body
# lines. Later slices append lld-reviewer, lld-writer and the rest.
# Why: each agent reads .claude/castor/<agent>.md first (for example
# `agents/lld-reviewer.md` `## Before reviewing`), so a repo can add per-agent
# conventions without editing the plugin.
CONVENTION_AGENTS="test-writer code-writer work-manager lld-reviewer lld-writer hld-writer agents-improver"
# Paths that must stay free of local paths and emails; absent paths are skipped.
# Why: the repo is public.
LEAK_PATHS="skills/implement-feature skills/spec-review skills/castor-init skills/worktree skills/code-review skills/pr-review skills/commit skills/share-pr skills/resolve-pr-comments skills/improve-agents agents shared docs/contract.md docs/migration.md tests/castor/fixtures"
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

# --- absence checks: every path the Phase 7 cut deletes stays deleted ----
# docs/castor/specs/2026-12-01-phases-4-7.md `### 4.11 Phase 7 keep/delete` marks each of these delete.
for rel in \
    tests/claude-code/test-executing-plans-scripts.sh \
    skills/executing-plans \
    skills/dispatching-parallel-agents \
    skills/using-superpowers/references/codex-tools.md \
    skills/using-superpowers/references/gemini-tools.md \
    skills/using-superpowers/references/pi-tools.md \
    skills/using-superpowers/references/antigravity-tools.md \
    skills/using-superpowers/references/hermes-tools.md \
    skills/using-superpowers/references/muse-tools.md; do
  if [ ! -e "$REPO_ROOT/$rel" ]; then
    pass "$rel is deleted"
  else
    fail "$rel is deleted"
  fi
done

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

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
