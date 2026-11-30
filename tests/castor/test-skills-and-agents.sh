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

SKILLS="implement-feature spec-review"
FIXTURE="$SCRIPT_DIR/fixtures/bad-plan.md"

SKILL_BYTES_MAX=9216
DESCRIPTION_CHARS_MAX=1024
REVIEWER_BYTES_MAX=16384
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
  if printf '%s' "$tools" | grep -qE '(^|[^A-Za-z])(Write|Edit)([^A-Za-z]|$)'; then
    fail "agents/$base.md tools has neither Write nor Edit (tools: $tools)"
  else
    pass "agents/$base.md tools has neither Write nor Edit"
  fi
done
if [ "$agent_count" -eq 0 ]; then
  fail "agents/*.md has at least one agent"
fi

# --- reviewer size budgets: check 8 ----------------------------------------
for reviewer in lld-reviewer spec-reviewer; do
  f="$AGENTS_DIR/$reviewer.md"
  if [ ! -f "$f" ]; then
    fail "agents/$reviewer.md within $REVIEWER_BYTES_MAX bytes (file missing)"
    continue
  fi
  size="$(byte_size "$f")"
  if [ "$size" -le "$REVIEWER_BYTES_MAX" ]; then
    pass "agents/$reviewer.md within $REVIEWER_BYTES_MAX bytes ($size)"
  else
    fail "agents/$reviewer.md within $REVIEWER_BYTES_MAX bytes ($size)"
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

# --- lld-reviewer rubric: checks 11-13 -------------------------------------
if [ -f "$LLD" ]; then
  items="$(grep -n '^- \*\*lld\.' "$LLD" || true)"
  if [ -n "$items" ]; then
    pass "agents/lld-reviewer.md has rubric item lines"
  else
    fail "agents/lld-reviewer.md has rubric item lines"
  fi

  malformed="$(printf '%s\n' "$items" | grep -v '^$' | grep -vE "^[0-9]+:${RUBRIC_RE#^}" || true)"
  if [ -z "$malformed" ]; then
    pass "every rubric item line matches the item format"
  else
    fail "every rubric item line matches the item format"
    printf '%s\n' "$malformed" | head -10 | sed 's/^/    /'
  fi

  ids="$(printf '%s\n' "$items" | grep -v '^$' | sed -E 's/^[0-9]+:- \*\*(lld\.[^*]*)\*\*.*/\1/')"
  dupes="$(printf '%s\n' "$ids" | grep -v '^$' | sort | uniq -d || true)"
  if [ -z "$dupes" ]; then
    pass "rubric ids are unique"
  else
    fail "rubric ids are unique"
    printf '%s\n' "$dupes" | sed 's/^/    duplicate: /'
  fi

  no_why="$(printf '%s\n' "$items" | grep -v '^$' | grep -v 'Why:' || true)"
  if [ -z "$no_why" ]; then
    pass "every rubric item line contains 'Why:'"
  else
    fail "every rubric item line contains 'Why:'"
    printf '%s\n' "$no_why" | head -10 | sed 's/^/    /'
  fi
else
  fail "agents/lld-reviewer.md has rubric item lines (file missing)"
  fail "every rubric item line matches the item format (file missing)"
  fail "rubric ids are unique (file missing)"
  fail "every rubric item line contains 'Why:' (file missing)"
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

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
