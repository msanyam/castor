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
CONVENTION_AGENTS="test-writer code-writer work-manager lld-reviewer lld-writer hld-writer agents-improver chore-runner"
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
for token in 'asked: "' 'tree='; do
  if [ -f "$CHORE_DOC" ] && section_line_has_all "$CHORE_DOC" '## Brief' "$token"; then
    pass "shared/background-chore.md ## Brief holds $token"
  else
    fail "shared/background-chore.md ## Brief holds $token"
  fi
done

# The doc's stopgap for share-pr must be gone. Why: left in, it keeps share-pr in
# the main thread although it has its own chore. The file test is needed because a
# missing doc does not hold the sentence either.
if [ -f "$CHORE_DOC" ] && ! grep -qF 'runs in the current thread until' "$CHORE_DOC"; then
  pass "shared/background-chore.md no longer runs share-pr in the current thread"
else
  fail "shared/background-chore.md no longer runs share-pr in the current thread"
fi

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
commit_path="skills/commit/SKILL.md agents/chore-runner.md shared/background-chore.md \
skills/commit-and-share-pr/SKILL.md skills/castor-init/SKILL.md skills/improve-agents/SKILL.md"
# A leading hyphen is excluded: `--no-verify` and `rev-parse --verify` are git flags.
if hits="$(cd "$REPO_ROOT" && grep -niE '(^|[^-A-Za-z])verify([^A-Za-z]|$)' $commit_path)"; then
  fail "the commit path has no verify step or key"
  printf '%s\n' "$hits" | cut -c1-120 | sed 's/^/      /'
else
  pass "the commit path has no verify step or key"
fi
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
if hits="$(grep -niE 'full test suite|run the suite|verify tests|tests (pass|fail)|<test command>' "$FINISH_SKILL")"; then
  fail "finishing-a-development-branch gates nothing on a test run"
  printf '%s\n' "$hits" | cut -c1-120 | sed 's/^/      /'
else
  pass "finishing-a-development-branch gates nothing on a test run"
fi
# Why: commit and share-pr run no checks, so this skill must not ask for them there.
if hits="$(grep -niE 'commit|push|PR creation|creating PRs' "$REPO_ROOT/skills/verification-before-completion/SKILL.md")"; then
  fail "verification-before-completion does not claim the commit or PR path"
  printf '%s\n' "$hits" | cut -c1-120 | sed 's/^/      /'
else
  pass "verification-before-completion does not claim the commit or PR path"
fi

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
