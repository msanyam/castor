#!/usr/bin/env bash
# Tests for skills/worktree/scripts/{create,setup} (contract C3). Every case runs
# in a temp dir against a temp bare origin and a clone on main; no network and
# no repo or global git config is touched. WORKTREE_SCRIPTS overrides the script
# directory, so a reconcile step can point it at a deliberately broken copy to
# prove the tests can fail.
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

# --- create twice: git error (C3 exit 1), no nesting -------------------------
run "$MAIN_CLONE" "$CREATE" feat/x
if [ "$RC" -eq 1 ]; then
  pass "create feat/x a second time exits 1 (git error)"
else
  fail "create feat/x a second time exits 1 (git error) (rc=$RC)"
fi
if [ ! -e "$MAIN_CLONE/.worktrees/feat-x/.worktrees" ] && [ ! -e "$MAIN_CLONE/.worktrees/feat-x/feat-x" ]; then
  pass "create feat/x a second time does not nest"
else
  fail "create feat/x a second time does not nest"
fi

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
