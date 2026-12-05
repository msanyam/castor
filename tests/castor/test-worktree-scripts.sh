#!/usr/bin/env bash
# Tests for skills/worktree/scripts/{create,setup}, defined by
# `skills/worktree/SKILL.md` `## Create` and `## Setup`. Every case runs in a temp
# dir against a temp bare origin and a clone on main; no network and no repo or
# global git config is touched. WORKTREE_SCRIPTS overrides the script directory,
# so a reconcile step can point it at a deliberately broken copy to prove the
# tests can fail.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKTREE_SCRIPTS="${WORKTREE_SCRIPTS:-$REPO_ROOT/skills/worktree/scripts}"
CREATE="$WORKTREE_SCRIPTS/create"
SETUP="$WORKTREE_SCRIPTS/setup"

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

# Local identity on every commit: the test must not depend on the user's config.
git_t() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

# new_clone <name> <gitignore-content> <manifest-body>
# Temp bare origin plus a clone on main with one pushed commit holding .gitignore
# and .claude/castor.yaml, and an untracked, gitignored .env. Sets CLONE.
new_clone() {
  local name="$1" ignore="$2" body="$3" origin seed
  origin="$TEST_ROOT/$name-origin.git"
  seed="$TEST_ROOT/$name-seed"
  CLONE="$TEST_ROOT/$name"
  git init -q --bare "$origin"
  git -C "$origin" symbolic-ref HEAD refs/heads/main
  git init -q "$seed"
  git -C "$seed" checkout -q -b main
  printf '%s\n' "$ignore" > "$seed/.gitignore"
  mkdir -p "$seed/.claude"
  printf '%s\n' "$body" > "$seed/.claude/castor.yaml"
  git -C "$seed" add .gitignore .claude/castor.yaml
  git_t -C "$seed" commit -q -m seed
  git -C "$seed" push -q "$origin" main
  git clone -q "$origin" "$CLONE"
  git -C "$CLONE" remote set-head origin main > /dev/null
  printf 'SECRET=1\n' > "$CLONE/.env"
}

MANIFEST='version: 1
base_branch: main
worktree:
  seed_files: [.env]
  install: [touch .installed]'
IGNORE='.worktrees/
.env
.installed'

# run <dir> <cmd...>: sets OUT, ERR (separate streams) and RC; never aborts.
run() {
  local dir="$1" outf errf
  shift
  outf="$TEST_ROOT/run.out"
  errf="$TEST_ROOT/run.err"
  (cd "$dir" && "$@") < /dev/null > "$outf" 2> "$errf"
  RC=$?
  OUT="$(cat "$outf")"
  ERR="$(cat "$errf")"
}

last_line() { printf '%s\n' "$1" | tail -n 1; }

echo "castor worktree scripts"

for s in "$CREATE" "$SETUP"; do
  if [ -x "$s" ]; then
    pass "$(basename "$s") exists and is executable"
  else
    fail "$(basename "$s") exists and is executable ($s)"
  fi
done

# --- create feat/x: path, seed symlink, install marker, branch --------------
new_clone main-case "$IGNORE" "$MANIFEST"
MAIN_CLONE="$CLONE"
run "$MAIN_CLONE" "$CREATE" feat/x
X_PATH="$(last_line "$OUT")"
if [ "$RC" -eq 0 ]; then
  pass "create feat/x exits 0"
else
  fail "create feat/x exits 0 (rc=$RC, stderr: $ERR)"
fi
if [ "$X_PATH" = "$MAIN_CLONE/.worktrees/feat-x" ]; then
  pass "create feat/x prints <clone>/.worktrees/feat-x as its last line"
else
  fail "create feat/x prints <clone>/.worktrees/feat-x as its last line (got: $X_PATH)"
fi
if [ -L "$MAIN_CLONE/.worktrees/feat-x/.env" ] \
    && [ "$(cd "$MAIN_CLONE/.worktrees/feat-x" && cat .env)" = "SECRET=1" ]; then
  pass "create feat/x symlinks .env from the main checkout"
else
  fail "create feat/x symlinks .env from the main checkout"
fi
if [ -f "$MAIN_CLONE/.worktrees/feat-x/.installed" ]; then
  pass "create feat/x runs install (.installed exists)"
else
  fail "create feat/x runs install (.installed exists)"
fi
if [ "$(git -C "$MAIN_CLONE/.worktrees/feat-x" branch --show-current 2> /dev/null)" = "feat/x" ]; then
  pass "create feat/x checks out branch feat/x"
else
  fail "create feat/x checks out branch feat/x"
fi

# --- create from inside a worktree must not nest ----------------------------
run "$MAIN_CLONE/.worktrees/feat-x" "$CREATE" feat/y
Y_PATH="$(last_line "$OUT")"
case "$Y_PATH" in
  "$MAIN_CLONE/.worktrees/feat-x/"*)
    fail "create feat/y from inside feat-x is not nested (got: $Y_PATH)" ;;
  "$MAIN_CLONE/.worktrees/"*)
    if [ "$RC" -eq 0 ] && [ -d "$Y_PATH" ]; then
      pass "create feat/y from inside feat-x lands under <clone>/.worktrees/, not nested"
    else
      fail "create feat/y from inside feat-x lands under <clone>/.worktrees/ (rc=$RC, stderr: $ERR)"
    fi ;;
  *)
    fail "create feat/y from inside feat-x lands under <clone>/.worktrees/ (got: $Y_PATH, rc=$RC)" ;;
esac

# --- create --no-setup skips install ----------------------------------------
run "$MAIN_CLONE" "$CREATE" feat/z --no-setup
Z_PATH="$(last_line "$OUT")"
if [ "$RC" -eq 0 ] && [ "$Z_PATH" = "$MAIN_CLONE/.worktrees/feat-z" ] && [ -d "$Z_PATH" ]; then
  pass "create feat/z --no-setup exits 0 and prints the worktree path"
else
  fail "create feat/z --no-setup exits 0 and prints the worktree path (rc=$RC, got: $Z_PATH)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/feat-z/.installed" ]; then
  pass "create feat/z --no-setup does not run install"
else
  fail "create feat/z --no-setup does not run install"
fi

# --- .worktrees not ignored: exit 1 naming .gitignore -----------------------
new_clone noignore "# nothing ignored" "$MANIFEST"
run "$CLONE" "$CREATE" feat/n
if [ "$RC" -eq 1 ]; then
  pass "create with .worktrees not ignored exits 1"
else
  fail "create with .worktrees not ignored exits 1 (rc=$RC)"
fi
case "$OUT $ERR" in
  *.gitignore*) pass "create with .worktrees not ignored names .gitignore" ;;
  *) fail "create with .worktrees not ignored names .gitignore (output: $OUT $ERR)" ;;
esac
if [ ! -e "$CLONE/.worktrees/feat-n" ]; then
  pass "create with .worktrees not ignored makes no worktree"
else
  fail "create with .worktrees not ignored makes no worktree"
fi

# --- bad branch names exit 2 ------------------------------------------------
check_reject() {
  local label="$1" arg="$2"
  run "$MAIN_CLONE" "$CREATE" "$arg"
  if [ "$RC" -eq 2 ]; then
    pass "create $label exits 2"
  else
    fail "create $label exits 2 (rc=$RC)"
  fi
}
check_reject "''" ""
check_reject "-x" "-x"
check_reject "a..b" "a..b"
check_reject "'a b'" "a b"

# --- setup is idempotent ----------------------------------------------------
run "$MAIN_CLONE" "$CREATE" feat/s --no-setup
S_PATH="$(last_line "$OUT")"
run "$MAIN_CLONE" "$SETUP" "$S_PATH"
RC1=$RC
TARGET1="$(readlink "$S_PATH/.env" 2> /dev/null)"
run "$MAIN_CLONE" "$SETUP" "$S_PATH"
RC2=$RC
if [ "$RC1" -eq 0 ] && [ "$RC2" -eq 0 ]; then
  pass "setup run twice exits 0 both times"
else
  fail "setup run twice exits 0 both times (rc=$RC1, $RC2; stderr: $ERR)"
fi
env_entries="$(find "$S_PATH" -maxdepth 1 -name '.env*' | wc -l | tr -d ' ')"
if [ -L "$S_PATH/.env" ] && [ "$env_entries" -eq 1 ]; then
  pass "setup run twice leaves one .env symlink"
else
  fail "setup run twice leaves one .env symlink (symlink entries: $env_entries)"
fi
TARGET2="$(readlink "$S_PATH/.env" 2> /dev/null)"
if [ -n "$TARGET1" ] && [ "$TARGET1" = "$TARGET2" ]; then
  pass "setup run twice keeps the same .env symlink target"
else
  fail "setup run twice keeps the same .env symlink target (got: $TARGET1 then $TARGET2)"
fi
if [ -f "$S_PATH/.installed" ]; then
  pass "setup runs install (.installed exists)"
else
  fail "setup runs install (.installed exists)"
fi

# --- a failing install exits 1 and names the command ------------------------
new_clone failinstall "$IGNORE" 'version: 1
base_branch: main
worktree:
  install: [false]'
run "$CLONE" "$CREATE" feat/f --no-setup
F_PATH="$(last_line "$OUT")"
run "$CLONE" "$SETUP" "$F_PATH"
if [ "$RC" -eq 1 ]; then
  pass "setup with install: [false] exits 1"
else
  fail "setup with install: [false] exits 1 (rc=$RC)"
fi
case "$ERR" in
  *false*) pass "setup with install: [false] names 'false' on stderr" ;;
  *) fail "setup with install: [false] names 'false' on stderr (stderr: $ERR)" ;;
esac

# --- an install command that reads stdin must not eat later install lines ----
new_clone stdin "$IGNORE" 'version: 1
base_branch: main
worktree:
  install: [cat, touch .b]'
run "$CLONE" "$CREATE" feat/i --no-setup
I_PATH="$(last_line "$OUT")"
run "$CLONE" "$SETUP" "$I_PATH"
if [ -f "$I_PATH/.b" ]; then
  pass "setup with install: [cat, touch .b] still runs the later command"
else
  fail "setup with install: [cat, touch .b] still runs the later command (rc=$RC, stderr: $ERR)"
fi

# --- git ref specials are rejected with exit 2 -------------------------------
check_reject "'@{-1}'" "@{-1}"
check_reject "'@'" "@"

# --- create twice: already exists (create's own check, exit 1), no nesting ----
run "$MAIN_CLONE" "$CREATE" feat/x
if [ "$RC" -eq 1 ]; then
  pass "create feat/x a second time exits 1 (already exists, create's own check)"
else
  fail "create feat/x a second time exits 1 (already exists, create's own check) (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/feat-x/.worktrees" ] && [ ! -e "$MAIN_CLONE/.worktrees/feat-x/feat-x" ]; then
  pass "create feat/x a second time does not nest"
else
  fail "create feat/x a second time does not nest"
fi

# --- helpers for the base-ref, detach and setup cases ------------------------
# commit_here <clone> <msg>: an empty commit on the clone's current branch, so
# local main is ahead of origin/main and a HEAD that equals origin/* is proof.
commit_here() { git_t -C "$1" commit -q --allow-empty -m "$2"; }

# check_head <label> <worktree> <expected-oid>
check_head() {
  local label="$1" wt="$2" want="$3" got
  got="$(git -C "$wt" rev-parse HEAD 2> /dev/null || true)"
  if [ -n "$want" ] && [ "$got" = "$want" ]; then
    pass "$label"
  else
    fail "$label (HEAD: $got, want: $want)"
  fi
}

NOBASE_MANIFEST='version: 1
worktree:
  install: [touch .installed]'

# --- create feat/a origin/other: explicit base-ref ---------------------------
new_clone baseref "$IGNORE" "$MANIFEST"
BR_CLONE="$CLONE"
git -C "$TEST_ROOT/baseref-seed" checkout -q -b other
git_t -C "$TEST_ROOT/baseref-seed" commit -q --allow-empty -m other
git -C "$TEST_ROOT/baseref-seed" push -q "$TEST_ROOT/baseref-origin.git" other
git -C "$BR_CLONE" fetch -q origin
commit_here "$BR_CLONE" "local-only"
run "$BR_CLONE" "$CREATE" feat/a origin/other --no-setup
check_head "create feat/a origin/other: worktree HEAD equals origin/other" \
  "$BR_CLONE/.worktrees/feat-a" "$(git -C "$BR_CLONE" rev-parse origin/other)"

# --- create falls back to origin/HEAD when the manifest has no base_branch ---
new_clone fallback "$IGNORE" "$NOBASE_MANIFEST"
FB_CLONE="$CLONE"
commit_here "$FB_CLONE" "local-only"
run "$FB_CLONE" "$CREATE" feat/a --no-setup
if [ "$RC" -eq 0 ]; then
  pass "create without base_branch exits 0 (falls back to origin/HEAD)"
else
  fail "create without base_branch exits 0 (rc=$RC, stderr: $ERR)"
fi
check_head "create without base_branch: worktree HEAD equals origin/main" \
  "$FB_CLONE/.worktrees/feat-a" "$(git -C "$FB_CLONE" rev-parse origin/main)"

# --- create on an existing local branch ignores the base ---------------------
new_clone existing "$IGNORE" "$MANIFEST"
EX_CLONE="$CLONE"
commit_here "$EX_CLONE" "distinct"
EX_OID="$(git -C "$EX_CLONE" rev-parse HEAD)"
git -C "$EX_CLONE" branch feat/b "$EX_OID"
git -C "$EX_CLONE" branch feat/b2 "$EX_OID"
run "$EX_CLONE" "$CREATE" feat/b --no-setup
check_head "create existing local branch feat/b: HEAD equals that branch's commit, not origin/main" \
  "$EX_CLONE/.worktrees/feat-b" "$EX_OID"
case "$ERR" in
  *"already exists, checking it out"*) pass "create existing local branch says it is checking the branch out" ;;
  *) fail "create existing local branch says it is checking the branch out (stderr: $ERR)" ;;
esac
run "$EX_CLONE" "$CREATE" feat/b2 --no-setup
if [ "$RC" -eq 0 ] && [ "$(last_line "$OUT")" = "$EX_CLONE/.worktrees/feat-b2" ]; then
  pass "create existing branch with --no-setup exits 0 and prints the path last"
else
  fail "create existing branch with --no-setup exits 0 and prints the path last (rc=$RC, got: $(last_line "$OUT"))"
fi

# --- create with no base source: exit 1 naming origin/HEAD -------------------
new_clone nobase "$IGNORE" "$NOBASE_MANIFEST"
git -C "$CLONE" remote set-head origin -d > /dev/null
# git >= 2.48 re-creates origin/HEAD on every fetch, and create fetches before
# it resolves the base; "never" keeps it unset (older git ignores the key).
git -C "$CLONE" config remote.origin.followRemoteHEAD never
run "$CLONE" "$CREATE" feat/a --no-setup
if [ "$RC" -eq 1 ]; then
  pass "create with no base source exits 1"
else
  fail "create with no base source exits 1 (rc=$RC)"
fi
case "$ERR" in
  *"origin/HEAD is unset"*) pass "create with no base source says origin/HEAD is unset" ;;
  *) fail "create with no base source says origin/HEAD is unset (stderr: $ERR)" ;;
esac
# base-branch's own message says "pass a base explicitly", which means nothing
# to a script that takes no arguments, so create adds the usable form.
case "$ERR" in
  *"create: could not resolve a base branch; pass one: create <branch> <base-ref>"*)
    pass "create with no base source hints at create <branch> <base-ref>" ;;
  *) fail "create with no base source hints at create <branch> <base-ref> (stderr: $ERR)" ;;
esac

# --- a failing setup keeps the worktree and prints its path last -------------
# failinstall (above) has worktree.install: [false]; run create with setup on.
run "$TEST_ROOT/failinstall" "$CREATE" feat/sf
SF_PATH="$(last_line "$OUT")"
if [ "$RC" -eq 1 ]; then
  pass "create with a failing setup exits 1"
else
  fail "create with a failing setup exits 1 (rc=$RC)"
fi
if [ "$SF_PATH" = "$TEST_ROOT/failinstall/.worktrees/feat-sf" ]; then
  pass "create with a failing setup prints the worktree path as the last stdout line"
else
  fail "create with a failing setup prints the worktree path as the last stdout line (got: $SF_PATH)"
fi
if [ -d "$TEST_ROOT/failinstall/.worktrees/feat-sf" ]; then
  pass "create with a failing setup leaves the worktree directory"
else
  fail "create with a failing setup leaves the worktree directory"
fi
case "$ERR" in
  *"worktree left at"*) pass "create with a failing setup says where the worktree was left" ;;
  *) fail "create with a failing setup says where the worktree was left (stderr: $ERR)" ;;
esac
case "$ERR" in
  *"/setup $TEST_ROOT/failinstall/.worktrees/feat-sf"*) pass "create with a failing setup names the rerun command with the path" ;;
  *) fail "create with a failing setup names the rerun command with the path (stderr: $ERR)" ;;
esac
# A path with a space must print a rerun command that survives a paste.
new_clone "fail install" "$IGNORE" 'version: 1
base_branch: main
worktree:
  install: [false]'
run "$CLONE" "$CREATE" feat/sp
case "$ERR" in
  *"/setup "*"fail\\ install/.worktrees/feat-sp"*) pass "create with a failing setup quotes a path containing a space" ;;
  *) fail "create with a failing setup quotes a path containing a space (stderr: $ERR)" ;;
esac

# --- create --detach: no branch, HEAD at the given oid -----------------------
DT_OID="$(git -C "$MAIN_CLONE" rev-parse HEAD)"
run "$MAIN_CLONE" "$CREATE" castor-review-1 "$DT_OID" --detach --no-setup
DT_PATH="$(last_line "$OUT")"
if [ "$RC" -eq 0 ] && [ "$DT_PATH" = "$MAIN_CLONE/.worktrees/castor-review-1" ] && [ -d "$DT_PATH" ]; then
  pass "create --detach exits 0 and prints the worktree path"
else
  fail "create --detach exits 0 and prints the worktree path (rc=$RC, got: $DT_PATH, stderr: $ERR)"
fi
check_head "create --detach: worktree HEAD is the given oid" "$DT_PATH" "$DT_OID"
if ! git -C "$DT_PATH" symbolic-ref -q HEAD > /dev/null 2>&1; then
  pass "create --detach leaves HEAD detached"
else
  fail "create --detach leaves HEAD detached"
fi
if ! git -C "$MAIN_CLONE" show-ref --verify --quiet refs/heads/castor-review-1; then
  pass "create --detach makes no branch"
else
  fail "create --detach makes no branch"
fi

run "$MAIN_CLONE" "$CREATE" castor-review-2 --detach --no-setup
if [ "$RC" -eq 2 ]; then
  pass "create --detach without a ref exits 2"
else
  fail "create --detach without a ref exits 2 (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/castor-review-2" ]; then
  pass "create --detach without a ref makes no worktree"
else
  fail "create --detach without a ref makes no worktree"
fi

# --detach needs a non-empty ref: an empty one would reach git and exit 1.
run "$MAIN_CLONE" "$CREATE" castor-review-3 "" --detach --no-setup
if [ "$RC" -eq 2 ]; then
  pass "create --detach with an empty ref exits 2"
else
  fail "create --detach with an empty ref exits 2 (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/castor-review-3" ]; then
  pass "create --detach with an empty ref makes no worktree"
else
  fail "create --detach with an empty ref makes no worktree"
fi

# --- a ref starting with '-' must not reach git as an option -----------------
# "create feat/q --orphan --no-setup" would otherwise create an orphan branch.
run "$MAIN_CLONE" "$CREATE" feat/q --orphan --no-setup
if [ "$RC" -eq 2 ]; then
  pass "create with a base-ref starting with '-' exits 2"
else
  fail "create with a base-ref starting with '-' exits 2 (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/feat-q" ] \
    && ! git -C "$MAIN_CLONE" show-ref --verify --quiet refs/heads/feat/q; then
  pass "create with a base-ref starting with '-' makes no worktree or branch"
else
  fail "create with a base-ref starting with '-' makes no worktree or branch"
fi
run "$MAIN_CLONE" "$CREATE" castor-review-4 --orphan --detach --no-setup
if [ "$RC" -eq 2 ]; then
  pass "create --detach with a ref starting with '-' exits 2"
else
  fail "create --detach with a ref starting with '-' exits 2 (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/castor-review-4" ]; then
  pass "create --detach with a ref starting with '-' makes no worktree"
else
  fail "create --detach with a ref starting with '-' makes no worktree"
fi

# --- setup outside a repo: exit 2 naming the problem -------------------------
mkdir "$TEST_ROOT/notrepo"
# The ceiling stops git's upward search at TEST_ROOT, so this holds even when
# TMPDIR sits inside a repository.
GIT_CEILING_DIRECTORIES="$TEST_ROOT" run "$TEST_ROOT/notrepo" "$SETUP" "$TEST_ROOT/notrepo"
if [ "$RC" -eq 2 ]; then
  pass "setup outside a repo exits 2"
else
  fail "setup outside a repo exits 2 (rc=$RC)"
fi
case "$ERR" in
  *"not inside a git repository"*) pass "setup outside a repo says not inside a git repository" ;;
  *) fail "setup outside a repo says not inside a git repository (stderr: $ERR)" ;;
esac

# --- setup when git fails for another reason: the cause is shown --------------
# A corrupt .git file makes rev-parse fail with "invalid gitfile format", not
# "not a git repository". Why: hiding git's stderr made every failure read as
# "not inside a git repository".
mkdir "$TEST_ROOT/badgit"
echo "garbage" > "$TEST_ROOT/badgit/.git"
GIT_CEILING_DIRECTORIES="$TEST_ROOT" run "$TEST_ROOT/badgit" "$SETUP" "$TEST_ROOT/badgit"
if [ "$RC" -eq 2 ]; then
  pass "setup with a corrupt .git exits 2"
else
  fail "setup with a corrupt .git exits 2 (rc=$RC)"
fi
case "$ERR" in
  *"not inside a git repository (git said: "*"invalid gitfile format"*) pass "setup with a corrupt .git shows git's own message" ;;
  *) fail "setup with a corrupt .git shows git's own message (stderr: $ERR)" ;;
esac

# --- setup on the main checkout: exit 1 --------------------------------------
run "$MAIN_CLONE" "$SETUP" "$MAIN_CLONE"
if [ "$RC" -eq 1 ]; then
  pass "setup on the main checkout exits 1"
else
  fail "setup on the main checkout exits 1 (rc=$RC)"
fi
case "$ERR" in
  *"is the main checkout"*) pass "setup on the main checkout says it is the main checkout" ;;
  *) fail "setup on the main checkout says it is the main checkout (stderr: $ERR)" ;;
esac

# --- setup on an unregistered directory inside the clone: exit 2, no links ---
mkdir "$MAIN_CLONE/notwt"
run "$MAIN_CLONE" "$SETUP" "$MAIN_CLONE/notwt"
if [ "$RC" -eq 2 ]; then
  pass "setup on an unregistered dir inside the clone exits 2"
else
  fail "setup on an unregistered dir inside the clone exits 2 (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/notwt/.env" ] && [ ! -L "$MAIN_CLONE/notwt/.env" ]; then
  pass "setup on an unregistered dir links no .env into it"
else
  fail "setup on an unregistered dir links no .env into it"
fi

# --- seed_any_of: second candidate present, then none present ----------------
ANYOF_MANIFEST='version: 1
base_branch: main
worktree:
  seed_any_of: [client/.env.local, client/.env]'
new_clone anyof "$IGNORE" "$ANYOF_MANIFEST"
AO_CLONE="$CLONE"
mkdir -p "$AO_CLONE/client"
printf 'A=1\n' > "$AO_CLONE/client/.env"
run "$AO_CLONE" "$CREATE" feat/ao --no-setup
AO_PATH="$(last_line "$OUT")"
run "$AO_CLONE" "$SETUP" "$AO_PATH"
if [ "$RC" -eq 0 ] && [ -L "$AO_PATH/client/.env" ] \
    && [ "$(readlink "$AO_PATH/client/.env")" = "$AO_CLONE/client/.env" ]; then
  pass "setup seed_any_of links the second candidate when the first is absent"
else
  fail "setup seed_any_of links the second candidate when the first is absent (rc=$RC, stderr: $ERR)"
fi
if [ ! -e "$AO_PATH/client/.env.local" ] && [ ! -L "$AO_PATH/client/.env.local" ]; then
  pass "setup seed_any_of links only one candidate"
else
  fail "setup seed_any_of links only one candidate"
fi

new_clone anyofnone "$IGNORE" "$ANYOF_MANIFEST"
run "$CLONE" "$CREATE" feat/an --no-setup
AN_PATH="$(last_line "$OUT")"
run "$CLONE" "$SETUP" "$AN_PATH"
if [ "$RC" -eq 0 ]; then
  pass "setup seed_any_of with none present exits 0"
else
  fail "setup seed_any_of with none present exits 0 (rc=$RC, stderr: $ERR)"
fi
case "$ERR" in
  *"none of worktree.seed_any_of"*) pass "setup seed_any_of with none present warns on stderr" ;;
  *) fail "setup seed_any_of with none present warns on stderr (stderr: $ERR)" ;;
esac

# --- worktree.setup command runs ---------------------------------------------
new_clone extrasetup "$IGNORE" 'version: 1
base_branch: main
worktree:
  setup: touch .setup-ran'
run "$CLONE" "$CREATE" feat/es --no-setup
ES_PATH="$(last_line "$OUT")"
run "$CLONE" "$SETUP" "$ES_PATH"
if [ -f "$ES_PATH/.setup-ran" ]; then
  pass "setup runs the worktree.setup command (.setup-ran exists)"
else
  fail "setup runs the worktree.setup command (.setup-ran exists) (rc=$RC, stderr: $ERR)"
fi

# --- a dangling symlink in the worktree is left alone ------------------------
# ln would otherwise write through it to a path outside the worktree.
run "$MAIN_CLONE" "$CREATE" feat/dl --no-setup
DL_PATH="$(last_line "$OUT")"
ln -s /nonexistent/x "$DL_PATH/.env"
run "$MAIN_CLONE" "$SETUP" "$DL_PATH"
# ln -s onto an existing name fails without writing through, so the readlink
# check alone cannot catch a regression that drops the -L guard: setup would
# exit 1 instead of reporting the file as already present.
if [ "$RC" -eq 0 ]; then
  pass "setup with a dangling .env symlink exits 0"
else
  fail "setup with a dangling .env symlink exits 0 (rc=$RC, stderr: $ERR)"
fi
case "$OUT" in
  *"= .env (already present)"*) pass "setup reports a dangling .env symlink as already present" ;;
  *) fail "setup reports a dangling .env symlink as already present (stdout: $OUT)" ;;
esac
if [ "$(readlink "$DL_PATH/.env")" = "/nonexistent/x" ]; then
  pass "setup leaves a dangling .env symlink pointing where it did"
else
  fail "setup leaves a dangling .env symlink pointing where it did (rc=$RC, got: $(readlink "$DL_PATH/.env" 2> /dev/null))"
fi
if [ ! -e /nonexistent/x ] && [ ! -e /nonexistent ]; then
  pass "setup does not write through a dangling symlink"
else
  fail "setup does not write through a dangling symlink"
fi

# --- a seed file absent from the main checkout warns and continues -----------
new_clone seedmissing "$IGNORE" 'version: 1
base_branch: main
worktree:
  seed_files: [.env, .absent]'
run "$CLONE" "$CREATE" feat/sm --no-setup
SM_PATH="$(last_line "$OUT")"
run "$CLONE" "$SETUP" "$SM_PATH"
if [ "$RC" -eq 0 ]; then
  pass "setup with a missing seed file exits 0"
else
  fail "setup with a missing seed file exits 0 (rc=$RC, stderr: $ERR)"
fi
case "$ERR" in
  *".absent absent from the main checkout"*) pass "setup with a missing seed file names it on stderr" ;;
  *) fail "setup with a missing seed file names it on stderr (stderr: $ERR)" ;;
esac
if [ -L "$SM_PATH/.env" ]; then
  pass "setup with a missing seed file still links the present ones"
else
  fail "setup with a missing seed file still links the present ones"
fi

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
