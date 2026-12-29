#!/usr/bin/env bash
# SC1010: "done" is a fixture branch name (the finished one), passed as an
# argument, never a misplaced loop keyword.
# shellcheck disable=SC1010
# Tests for shared/stale-scan and shared/stale-verdict.jq, the read-only scan
# behind the stale-cleaner agent. Every case builds its own tiny repo under one
# mktemp dir with its own HOME and git config; remotes are local bare repos and
# gh is a stub, so there is no network. No removal command the scan prints is
# ever run. STALE_SCAN overrides the script, so a reconcile step can point it at
# a deliberately broken copy to prove the tests can fail.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SCAN="${STALE_SCAN:-$REPO_ROOT/shared/stale-scan}"

PASSES=0
FAILURES=0
pass() { echo "  [PASS] $1"; PASSES=$((PASSES + 1)); }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

# Two steps and a sanity check before the trap: a failed mktemp must never
# leave the EXIT trap pointing at the repo root.
RAW_ROOT="$(mktemp -d /tmp/stale-scan-test.XXXXXX)" || { echo "mktemp -d failed" >&2; exit 1; }
[ -n "$RAW_ROOT" ] && [ -d "$RAW_ROOT" ] || { echo "bad temp root" >&2; exit 1; }
TEST_ROOT="$(cd "$RAW_ROOT" && pwd -P)"
case "$TEST_ROOT" in "" | "/" | "$REPO_ROOT") echo "unsafe temp root" >&2; exit 1 ;; esac
# The chmod covers a run interrupted while a test holds a directory unreadable,
# the kill one interrupted while a background process is running.
SLEEPER=""
trap '[ -z "$SLEEPER" ] || kill -- "$SLEEPER" 2> /dev/null;chmod -R u+rwX "$TEST_ROOT" 2> /dev/null; rm -rf "$TEST_ROOT"' EXIT

# Nothing from the user's git setup (hooks, signing, default branch) may leak in.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OPTIONAL_LOCKS GH_REPO
# Some fixtures give origin a github.com URL that insteadOf turns into a local
# path. Why: if that rewrite ever failed, git must not reach the real host.
export GIT_ALLOW_PROTOCOL=file
mkdir -p "$TEST_ROOT/home" "$TEST_ROOT/bin"
export HOME="$TEST_ROOT/home"
export XDG_CONFIG_HOME="$TEST_ROOT/home/.config"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export GIT_CEILING_DIRECTORIES="$TEST_ROOT"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# Commits and reflogs are 2 days old: under 1 day is a "recent" item, 30 days or
# more is "idle", and either would change the verdicts below.
FIXTURE_EPOCH=$(($(date +%s) - 172800))
export GIT_COMMITTER_DATE="@$FIXTURE_EPOCH +0000"
export GIT_AUTHOR_DATE="@$FIXTURE_EPOCH +0000"

printf '#!/bin/sh\nexit 1\n' > "$TEST_ROOT/bin/gh"
chmod +x "$TEST_ROOT/bin/gh"
REAL_GIT="$(command -v git)"
export PATH="$TEST_ROOT/bin:$PATH"

# --- running the scan ---------------------------------------------------------

# run <cwd> [args...]: sets OUT, ERR (separate streams) and RC.
run() {
  local dir="$1"
  shift
  (cd "$dir" && "$SCAN" "$@") < /dev/null > "$TEST_ROOT/run.out" 2> "$TEST_ROOT/run.err"
  RC=$?
  OUT="$(cat "$TEST_ROOT/run.out")"
  ERR="$(cat "$TEST_ROOT/run.err")"
}

# scan <repo> [args...]: run from inside the repo, naming it with --repo.
scan() {
  local repo="$1"
  shift
  run "$repo" --repo "$repo" "$@"
}

# --- reading the report -------------------------------------------------------

# top <jq-filter>
top() { printf '%s' "$OUT" | jq -r "$1" 2> /dev/null; }

# bq <branch> <jq-filter>: the filter applied to the one branch item of that name.
# Prints nothing when there is no such item or more than one.
bq() {
  printf '%s' "$OUT" | jq -r --arg n "$1" \
    '[.items[] | select(.kind == "branch" and .name == $n)]
     | if length == 1 then .[0] else empty end | '"$2" 2> /dev/null
}

# wq <path> <jq-filter>: the same for the worktree item at that path.
# oq <path> <jq-filter>: the same for the orphan item at that path.
iq() {
  printf '%s' "$OUT" | jq -r --arg k "$1" --arg p "$2" \
    '[.items[] | select(.kind == $k and .path == $p)]
     | if length == 1 then .[0] else empty end | '"$3" 2> /dev/null
}
wq() { iq worktree "$1" "$2"; }
oq() { iq orphan "$1" "$2"; }

v() { bq "$1" .verdict; }
r() { bq "$1" '.reasons | join(",")'; }
wv() { wq "$1" .verdict; }
wr() { wq "$1" '.reasons | join(",")'; }

# --- assertions ---------------------------------------------------------------

# eq <label> <got> <want>
eq() {
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1 (got: '$2', want: '$3', rc=${RC:-}, stderr: ${ERR:-})"
  fi
}

# has <label> <comma-joined-reasons> <code>
has() {
  case ",$2," in
    *",$3,"*) pass "$1" ;;
    *) fail "$1 (reasons: '$2', want to include: '$3', rc=${RC:-}, stderr: ${ERR:-})" ;;
  esac
}

# holds <label> <jq-boolean-filter>: true for the whole report.
holds() {
  if [ -n "$OUT" ] && printf '%s' "$OUT" | jq -e "$2" > /dev/null 2>&1; then
    pass "$1"
  else
    fail "$1 (filter: $2, rc=${RC:-}, stderr: ${ERR:-})"
  fi
}

# kept <label> <bq|wq|oq> <name-or-path> <reason>: kept for that reason, with no
# command.
kept() {
  eq "$1: kept" "$("$2" "$3" .verdict)" keep
  has "$1: reason" "$("$2" "$3" '.reasons | join(",")')" "$4"
  eq "$1: no command" "$("$2" "$3" .command)" null
}

# noted <label> <path> <blocking-path> [oq]: a note on the item names it.
noted() {
  local q="${4:-wq}"
  case "$("$q" "$2" '.notes | join("\n")')" in
    *"$3"*) pass "$1: a note names $3" ;;
    *) fail "$1: a note names $3 (notes: $("$q" "$2" '.notes | tojson'))" ;;
  esac
}

# check_error <label> <want-rc>: exit code, no stdout, a "stale-scan: " message.
check_error() {
  eq "$1 exits $2" "$RC" "$2"
  eq "$1 prints nothing on stdout" "$OUT" ""
  if grep -q '^stale-scan: .' "$TEST_ROOT/run.err"; then
    pass "$1 says why on stderr"
  else
    fail "$1 says why on stderr (stderr: $ERR)"
  fi
}

# shwords <string>: the words a shell would split it into, one per line, without
# evaluating anything, so a badly quoted name cannot run code in this test.
# Exit 1 on an open quote or on any character the shell would act on.
shwords() {
  printf '%s' "$1" | awk '
    BEGIN { RS = "\001" }
    {
      q = ""; w = ""; have = 0
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (q == "\047") { if (c == "\047") q = ""; else w = w c; continue }
        if (q == "\"") {
          if (c == "\"") q = ""
          else if (c == "$" || c == "`" || c == "\\") exit 1
          else w = w c
          continue
        }
        if (c == "\047" || c == "\"") { q = c; have = 1 }
        else if (c == "\\") { i++; w = w substr($0, i, 1); have = 1 }
        else if (c == " " || c == "\t") { if (have) print w; w = ""; have = 0 }
        else if (index("$`;&|<>()*?[]{}~#!\n", c)) exit 1
        else { w = w c; have = 1 }
      }
      if (q != "") exit 1
      if (have) print w
    }'
}

# words <label> <command-string> <word>...: the string splits into exactly these.
words() {
  local label="$1" str="$2" got
  shift 2
  if got="$(shwords "$str")" && [ "$got" = "$(printf '%s\n' "$@")" ]; then
    pass "$label"
  else
    fail "$label (string: $str)"
  fi
}

# run_check <printed-check>: runs it from outside the repo, but only once it reads
# as one of the three read-only git calls with no shell syntax in it. Sets
# CHECK_OUT and CHECK_ERR; returns its exit code, or 99 when it was not run.
run_check() {
  local got verb rc
  CHECK_OUT="" CHECK_ERR=""
  got="$(shwords "$1")" || return 99
  [ "$(printf '%s\n' "$got" | sed -n '1,2p')" = "$(printf 'git\n-C')" ] || return 99
  verb="$(printf '%s\n' "$got" | sed -n '4,5p' | tr '\n' ' ')"
  case "$verb" in
    "rev-parse HEAD " | "rev-parse --verify " | "worktree list " | "--no-optional-locks status ") ;;
    *) return 99 ;;
  esac
  CHECK_OUT="$(cd "$TEST_ROOT" && sh -c "$1" 2> "$TEST_ROOT/check.err")"
  rc=$?
  CHECK_ERR="$(cat "$TEST_ROOT/check.err")"
  return "$rc"
}

# has_warning <label> <whole warning>
has_warning() {
  if printf '%s' "$OUT" | jq -e --arg w "$2" 'any(.warnings[]; . == $w)' > /dev/null 2>&1; then
    pass "$1"
  else
    fail "$1 (want: '$2', warnings: $(top '.warnings | tojson'), rc=${RC:-}, stderr: ${ERR:-})"
  fi
}

# --- fixtures -----------------------------------------------------------------

# new_repo <dir-name> [initial-branch]: one commit holding "file". Sets REPO.
new_repo() {
  REPO="$TEST_ROOT/$1"
  git init -q "$REPO"
  git -C "$REPO" symbolic-ref HEAD "refs/heads/${2:-main}"
  echo base > "$REPO/file"
  git -C "$REPO" add file
  git -C "$REPO" commit -q -m seed
}

# commit_on <dir> <message>
commit_on() { git -C "$1" commit -q --allow-empty -m "$2"; }

# merged_branch <repo> <name> [into]: a commit on <name>, merged with --no-ff, so
# the tip is in <into> but off its first-parent line. Leaves <into> checked out.
merged_branch() {
  local into="${3:-main}"
  git -C "$1" switch -q -c "$2" "$into"
  commit_on "$1" "work on $2"
  git -C "$1" switch -q "$into"
  git -C "$1" merge -q --no-ff -m "merge $2" "$2"
}

# merged_worktree <repo> <branch> <path>
merged_worktree() {
  merged_branch "$1" "$2"
  git -C "$1" worktree add -q "$3" "$2"
}

# manifest <repo> <yaml>
manifest() {
  mkdir -p "$1/.claude"
  printf '%s\n' "$2" > "$1/.claude/castor.yaml"
}

# add_origin <repo>: a bare local origin holding every local branch.
add_origin() {
  git init -q --bare "$1-origin.git"
  git -C "$1-origin.git" symbolic-ref HEAD refs/heads/main
  git -C "$1" remote add origin "$1-origin.git"
  git -C "$1" push -q origin --all
}

# failing_git <bin-dir> <subcommand>: a git that exits 128 for that subcommand,
# with two lines on stderr, and passes everything else through.
failing_git() {
  mkdir "$1"
  printf '#!/bin/sh\ncase " $* " in *" %s "*) printf "stub failure\\nstub second line\\n" >&2; exit 128 ;; esac\nexec "%s" "$@"\n' \
    "$2" "$REAL_GIT" > "$1/git"
  chmod +x "$1/git"
}

# path_without <new-dir> <tool>: a PATH directory holding every tool on PATH but
# that one. Links only; the first of a name wins, as on PATH.
path_without() {
  local d IFS=:
  mkdir "$1"
  for d in $PATH; do
    [ ! -d "$d" ] || ln -s "$d"/* "$1"/ 2> /dev/null
  done
  rm -f "$1/$2"
}

# iso_at <epoch>: as a chat time is written, in UTC.
iso_at() { jq -nr --argjson e "$1" '$e | todate'; }
iso_ago() { iso_at $(($(date +%s) - $1)); }

# capture_scan <repo> [args...]: a scan that also keeps, in $FACTS, the facts it
# handed to stale-verdict.jq.
FACTS="$TEST_ROOT/facts.json"
mkdir "$TEST_ROOT/jqbin"
printf '#!/bin/sh\ncase "$*" in *stale-verdict.jq*) tee "%s" | "%s" "$@" ;; *) exec "%s" "$@" ;; esac\n' \
  "$FACTS" "$(command -v jq)" "$(command -v jq)" > "$TEST_ROOT/jqbin/jq"
chmod +x "$TEST_ROOT/jqbin/jq"
capture_scan() {
  rm -f "$FACTS"
  PATH="$TEST_ROOT/jqbin:$PATH" scan "$@"
}

# fact <worktree-path> <jq-filter>: the filter applied to that worktree's facts.
fact() { jq -r --arg p "$1" ".worktrees[] | select(.path == \$p) | $2" "$FACTS" 2> /dev/null; }

# exclude <repo> <pattern>...: ignored in the repo and in all its worktrees.
exclude() {
  local repo="$1"
  shift
  mkdir -p "$repo/.git/info"
  printf '%s\n' "$@" >> "$repo/.git/info/exclude"
}

# put <file> [content]: write it, making the directories above it.
put() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "${2:-only copy}" > "$1"
}

# reads_clean <label> <worktree>: git status shows nothing, so only a further
# check can keep the worktree.
reads_clean() {
  eq "$1: fixture, ${2##*/} reads as clean" \
    "$(git -C "$2" status --porcelain --untracked-files=all; echo "rc=$?")" "rc=0"
}

sha_of() { git -C "$1" rev-parse "$2"; }
short12() { printf '%.12s' "$1"; }

# --- verdicts -----------------------------------------------------------------

test_scan_merged_branch_is_candidate() {
  local t=test_scan_merged_branch_is_candidate sha
  new_repo merged
  merged_branch "$REPO" done
  sha="$(sha_of "$REPO" done)"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v done)" candidate
  eq "$t: reasons" "$(r done)" merged
  eq "$t: sha is the full tip" "$(bq done .sha)" "$sha"
  eq "$t: id carries the tip" "$(bq done .id)" "branch:done@$(short12 "$sha")"
  eq "$t: requires nothing" "$(bq done .requires)" null
  eq "$t: a branch has no status_check" "$(bq done .status_check)" null
  words "$t: command is branch -D" "$(bq done .command)" git -C "$REPO" branch -D done
  words "$t: tip_check" "$(bq done .tip_check)" git -C "$REPO" rev-parse --verify refs/heads/done
  words "$t: restore recreates the tip" "$(bq done .restore)" git -C "$REPO" branch done "$sha"
}

test_scan_fresh_branch_is_kept() {
  local t=test_scan_fresh_branch_is_kept
  new_repo fresh
  git -C "$REPO" branch fast-forwarded
  commit_on "$REPO" "main moves on"
  git -C "$REPO" branch fresh

  scan "$REPO"

  eq "$t: a new branch is kept" "$(v fresh)" keep
  eq "$t: a new branch has no evidence" "$(r fresh)" no-evidence
  eq "$t: a new branch has no command" "$(bq fresh .command)" null
  eq "$t: a tip further back on the first-parent line is kept" "$(v fast-forwarded)" keep
  eq "$t: a tip further back on the first-parent line has no evidence" "$(r fast-forwarded)" no-evidence
}

test_scan_unmerged_commits_are_kept() {
  local t=test_scan_unmerged_commits_are_kept wt det
  new_repo unmerged
  wt="$TEST_ROOT/unmerged-wt"
  det="$TEST_ROOT/unmerged-det"
  git -C "$REPO" switch -q -c wip
  commit_on "$REPO" "only copy on wip"
  git -C "$REPO" switch -q main
  commit_on "$REPO" "main moves on"
  git -C "$REPO" worktree add -q -b wip-in-worktree "$wt" main
  commit_on "$wt" "only copy in a worktree"
  git -C "$REPO" worktree add -q --detach "$det" main
  commit_on "$det" "only copy on a detached HEAD"

  scan "$REPO"

  eq "$t: unmerged branch is kept" "$(v wip)" keep
  eq "$t: unmerged branch has no command" "$(bq wip .command)" null
  eq "$t: worktree with unmerged commits is kept" "$(wv "$wt")" keep
  eq "$t: its branch is kept" "$(v wip-in-worktree)" keep
  eq "$t: detached worktree with unmerged commits is kept" "$(wv "$det")" keep
  eq "$t: detached worktree has no command" "$(wq "$det" .command)" null
}

test_scan_default_and_protected_are_kept() {
  local t=test_scan_default_and_protected_are_kept sha n
  local protected="master trunk develop dev staging stage production prod qa uat release/1 hotfix/1"
  local lookalikes="releases/1 qa-2 feature/main"
  new_repo protected
  merged_branch "$REPO" done
  sha="$(sha_of "$REPO" done)"
  for n in $protected $lookalikes; do git -C "$REPO" branch "$n" "$sha"; done

  scan "$REPO"

  eq "$t: main is kept" "$(v main)" keep
  has "$t: main is protected" "$(r main)" protected-branch
  for n in $protected; do
    eq "$t: merged $n is kept" "$(v "$n")" keep
    has "$t: merged $n is protected" "$(r "$n")" protected-branch
  done
  # Same tip as the protected ones, so only the name separates them.
  for n in $lookalikes; do
    eq "$t: merged $n is not protected by its look" "$(v "$n")" candidate
  done
}

test_scan_base_and_remote_head_are_protected() {
  local t=test_scan_base_and_remote_head_are_protected sha
  new_repo basehead
  git -C "$REPO" branch integration
  git -C "$REPO" switch -q integration
  merged_branch "$REPO" done integration
  sha="$(sha_of "$REPO" done)"
  git -C "$REPO" branch stable "$sha"
  manifest "$REPO" 'base_branch: integration'
  add_origin "$REPO"
  git -C "$REPO" remote set-head origin stable > /dev/null
  git -C "$REPO" switch -q main

  scan "$REPO"

  eq "$t: base comes from the manifest" "$(top .base)" integration
  has "$t: the base branch is protected" "$(r integration)" protected-branch
  eq "$t: origin/HEAD's target is kept" "$(v stable)" keep
  has "$t: origin/HEAD's target is protected" "$(r stable)" protected-branch
  eq "$t: a plain merged branch is still a candidate" "$(v done)" candidate
}

test_scan_comparison_prefers_origin_base() {
  local t=test_scan_comparison_prefers_origin_base
  new_repo originbase
  add_origin "$REPO"
  git -C "$REPO" remote set-head origin main > /dev/null
  merged_branch "$REPO" merged-on-origin
  git -C "$REPO" push -q origin main
  git -C "$REPO" reset -q --hard HEAD~1
  merged_branch "$REPO" merged-locally-only

  scan "$REPO"

  eq "$t: base has no origin/ prefix" "$(top .base)" main
  eq "$t: merged into origin/main is a candidate" "$(v merged-on-origin)" candidate
  eq "$t: merged into local main only is kept" "$(v merged-locally-only)" keep
}

test_scan_local_master_is_the_last_fallback() {
  local t=test_scan_local_master_is_the_last_fallback
  new_repo masteronly master
  merged_branch "$REPO" done master

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: base" "$(top .base)" master
  eq "$t: merged branch is judged against it" "$(v done)" candidate
  case "$ERR" in
    *base-branch*) fail "$t: a recovered base-branch failure prints nothing (stderr: $ERR)" ;;
    *) pass "$t: a recovered base-branch failure prints nothing" ;;
  esac
}

test_scan_main_checkout_branch_is_kept() {
  local t=test_scan_main_checkout_branch_is_kept other reasons
  new_repo maincheckout
  other="$TEST_ROOT/maincheckout-other"
  merged_branch "$REPO" in-main-checkout
  git -C "$REPO" worktree add -q -b elsewhere "$other" main
  git -C "$REPO" switch -q in-main-checkout

  run "$other"

  eq "$t: exit 0" "$RC" 0
  eq "$t: the main checkout's branch is kept" "$(v in-main-checkout)" keep
  reasons="$(r in-main-checkout)"
  case ",$reasons," in
    *,main-checkout,* | *,worktree-kept,*) pass "$t: the reason names the checkout" ;;
    *) fail "$t: the reason names the checkout (reasons: '$reasons')" ;;
  esac
  eq "$t: the main checkout is listed" "$(wq "$REPO" .kind)" worktree
  holds "$t: the main checkout is never removable" \
    "all(.items[] | select(.kind != \"branch\" and .path == \"$REPO\"); .verdict == \"keep\" and .command == null)"
}

test_scan_current_worktree_is_kept() {
  local t=test_scan_current_worktree_is_kept wt
  new_repo current
  wt="$TEST_ROOT/current-wt"
  merged_worktree "$REPO" done "$wt"
  mkdir "$wt/sub"

  # Control: the same worktree is removable when nobody is in it.
  scan "$REPO"
  eq "$t: control, candidate when the caller is elsewhere" "$(wv "$wt")" candidate

  run "$wt/sub"
  eq "$t: caller inside it, exit 0" "$RC" 0
  eq "$t: caller inside it, worktree kept" "$(wv "$wt")" keep
  has "$t: caller inside it, reason" "$(wr "$wt")" current-worktree
  eq "$t: caller inside it, branch kept" "$(v done)" keep

  run "$REPO" --repo "$wt"
  eq "$t: named by --repo, worktree kept" "$(wv "$wt")" keep
  has "$t: named by --repo, reason" "$(wr "$wt")" current-worktree
  eq "$t: named by --repo, branch kept" "$(v done)" keep

  run "$wt" --repo "$REPO"
  eq "$t: caller inside it with --repo elsewhere, worktree kept" "$(wv "$wt")" keep
  has "$t: caller inside it with --repo elsewhere, reason" "$(wr "$wt")" current-worktree
  eq "$t: caller inside it with --repo elsewhere, branch kept" "$(v done)" keep
}

test_scan_dirty_and_untracked_are_kept() {
  local t=test_scan_dirty_and_untracked_are_kept edited staged untracked
  new_repo dirty
  edited="$TEST_ROOT/dirty-edited"
  staged="$TEST_ROOT/dirty-staged"
  untracked="$TEST_ROOT/dirty-untracked"
  merged_worktree "$REPO" edited "$edited"
  merged_worktree "$REPO" staged "$staged"
  merged_worktree "$REPO" untracked "$untracked"
  git -C "$REPO" config status.showUntrackedFiles no
  echo change >> "$edited/file"
  echo new > "$staged/added"
  git -C "$staged" add added
  echo notes > "$untracked/notes"
  eq "$t: fixture, plain status hides the untracked file" "$(git -C "$untracked" status --porcelain)" ""

  scan "$REPO"

  kept "$t: tracked edit" wq "$edited" dirty
  kept "$t: tracked edit, branch" bq edited worktree-kept
  kept "$t: staged file" wq "$staged" dirty
  kept "$t: untracked file" wq "$untracked" dirty
  eq "$t: untracked file, branch kept" "$(v untracked)" keep
}

# "ignore = all" hides the submodule from a plain status, and removing the
# worktree would take the file with it.
test_scan_ignored_submodule_work_is_kept() {
  local t=test_scan_ignored_submodule_work_is_kept sub wt check rc
  new_repo submodule-source
  sub="$REPO"
  new_repo submodule
  wt="$TEST_ROOT/submodule-wt"
  git -C "$REPO" -c protocol.file.allow=always submodule --quiet add "$sub" sub
  git -C "$REPO" config -f .gitmodules submodule.sub.ignore all
  git -C "$REPO" add .gitmodules
  git -C "$REPO" commit -q -m "add submodule"
  merged_worktree "$REPO" done "$wt"
  git -C "$wt" -c protocol.file.allow=always submodule --quiet update --init

  scan "$REPO"
  case ",$(wr "$wt")," in
    ,, | *,dirty,*) fail "$t: control, not dirty before the new file (reasons: '$(wr "$wt")')" ;;
    *) pass "$t: control, not dirty before the new file" ;;
  esac

  echo "only copy" > "$wt/sub/notes"
  reads_clean "$t" "$wt"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" dirty
  eq "$t: branch kept" "$(v done)" keep

  check="$(wq "$wt" .status_check)"
  run_check "$check"
  rc=$?
  eq "$t: printed status_check exits 0" "$rc" 0
  case "$CHECK_OUT" in
    *" sub"*) pass "$t: printed status_check prints the change" ;;
    *) fail "$t: printed status_check prints the change (got: '$CHECK_OUT', command: $check)" ;;
  esac
}

# Both directions: another index can hide a staged change or invent one.
test_scan_inherited_git_index_file_is_ignored() {
  local t=test_scan_inherited_git_index_file_is_ignored clean staged index
  new_repo indexenv
  clean="$TEST_ROOT/indexenv-clean"
  staged="$TEST_ROOT/indexenv-staged"
  merged_worktree "$REPO" clean "$clean"
  merged_worktree "$REPO" staged "$staged"
  # Staged only: the file on disk matches HEAD again, so only the index shows it.
  echo change >> "$staged/file"
  git -C "$staged" add file
  echo base > "$staged/file"
  eq "$t: fixture, another index hides the staged change" \
    "$(GIT_INDEX_FILE="$REPO/.git/index" git -C "$staged" --no-optional-locks status --porcelain; echo "rc=$?")" \
    "rc=0"

  # The main checkout's index, then one that does not exist.
  for index in "$REPO/.git/index" "$TEST_ROOT/indexenv-none"; do
    GIT_INDEX_FILE="$index" scan "$REPO"

    eq "$t: ${index##*/}, exit 0" "$RC" 0
    eq "$t: ${index##*/}, clean worktree is a candidate" "$(wv "$clean")" candidate
    eq "$t: ${index##*/}, staged change is kept" "$(wv "$staged")" keep
    has "$t: ${index##*/}, staged change reason" "$(wr "$staged")" dirty
  done
}

test_scan_locked_worktree_is_kept() {
  local t=test_scan_locked_worktree_is_kept wt
  new_repo locked
  wt="$TEST_ROOT/locked-wt"
  merged_worktree "$REPO" done "$wt"
  git -C "$REPO" worktree lock "$wt"

  scan "$REPO"

  kept "$t" wq "$wt" locked
  eq "$t: branch kept" "$(v done)" keep
}

test_scan_clean_merged_worktree_is_candidate() {
  local t=test_scan_clean_merged_worktree_is_candidate wt sha id
  new_repo cleanwt
  wt="$TEST_ROOT/cleanwt-wt"
  merged_worktree "$REPO" done "$wt"
  sha="$(sha_of "$REPO" done)"
  id="worktree:$wt@$(short12 "$sha")"

  scan "$REPO"

  eq "$t: worktree is a candidate" "$(wv "$wt")" candidate
  eq "$t: worktree shows the branch's evidence" "$(wr "$wt")" merged
  eq "$t: worktree id" "$(wq "$wt" .id)" "$id"
  eq "$t: worktree sha" "$(wq "$wt" .sha)" "$sha"
  eq "$t: worktree requires nothing" "$(wq "$wt" .requires)" null
  words "$t: worktree command" "$(wq "$wt" .command)" git -C "$REPO" worktree remove "$wt"
  words "$t: worktree tip_check" "$(wq "$wt" .tip_check)" git -C "$wt" rev-parse HEAD
  words "$t: worktree status_check" "$(wq "$wt" .status_check)" \
    git -C "$wt" --no-optional-locks status --porcelain --untracked-files=all --ignore-submodules=none
  words "$t: worktree restore" "$(wq "$wt" .restore)" git -C "$REPO" branch done "$sha"
  eq "$t: branch is a candidate" "$(v done)" candidate
  eq "$t: branch requires the worktree first" "$(bq done .requires)" "$id"
}

test_scan_path_with_space_and_quote() {
  local t=test_scan_path_with_space_and_quote wt wtsha sha
  # Literal on purpose: a shell must never expand or split this branch name.
  local evil='a$(id);b'\''c'
  new_repo "re po's"
  wt="$TEST_ROOT/wt dir's"
  merged_worktree "$REPO" done "$wt"
  merged_branch "$REPO" "$evil"
  wtsha="$(sha_of "$REPO" done)"
  sha="$(sha_of "$REPO" "refs/heads/$evil")"

  # The splitter has to reject unquoted text, or the checks below prove nothing.
  if shwords "git branch x $evil" > /dev/null; then
    fail "$t: fixture, the word splitter rejects an unquoted name"
  else
    pass "$t: fixture, the word splitter rejects an unquoted name"
  fi

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  words "$t: worktree command" "$(wq "$wt" .command)" git -C "$REPO" worktree remove "$wt"
  words "$t: worktree tip_check" "$(wq "$wt" .tip_check)" git -C "$wt" rev-parse HEAD
  words "$t: worktree status_check" "$(wq "$wt" .status_check)" \
    git -C "$wt" --no-optional-locks status --porcelain --untracked-files=all --ignore-submodules=none
  words "$t: worktree restore" "$(wq "$wt" .restore)" git -C "$REPO" branch done "$wtsha"
  words "$t: odd branch command" "$(bq "$evil" .command)" git -C "$REPO" branch -D "$evil"
  words "$t: odd branch restore" "$(bq "$evil" .restore)" git -C "$REPO" branch "$evil" "$sha"
  words "$t: odd branch tip_check" "$(bq "$evil" .tip_check)" \
    git -C "$REPO" rev-parse --verify "refs/heads/$evil"
}

test_scan_unreadable_status_is_kept() {
  local t=test_scan_unreadable_status_is_kept wt
  new_repo broken
  wt="$TEST_ROOT/broken-wt"
  merged_worktree "$REPO" done "$wt"
  echo garbage > "$wt/.git"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" check-failed
  eq "$t: branch kept" "$(v done)" keep
}

# git status exits 0 on a directory it cannot open and only warns, so the files
# inside look like they are not there.
test_scan_unopenable_directory_is_kept() {
  local t=test_scan_unopenable_directory_is_kept wt
  new_repo sealed
  wt="$TEST_ROOT/sealed-wt"
  merged_worktree "$REPO" done "$wt"
  mkdir "$wt/sealed"
  echo "only copy" > "$wt/sealed/notes"
  chmod 000 "$wt/sealed"
  if ls "$wt/sealed" > /dev/null 2>&1; then
    chmod 755 "$wt/sealed"
    echo "  [SKIP] $t: a mode 000 directory is still readable (running as root?)"
    return
  fi
  reads_clean "$t" "$wt" 2> /dev/null

  scan "$REPO"
  chmod 755 "$wt/sealed"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" check-failed
  # The ignored-file listing fails here too, so only this note pins the status read.
  noted "$t" "$wt" "check failed: status"
  eq "$t: branch kept" "$(v done)" keep
  eq "$t: branch has no command" "$(bq done .command)" null
}

# With its .git file gone, git answers for the repo around the worktree, and an
# ignored folder reads as clean there.
test_scan_nested_worktree_without_git_file_is_kept() {
  local t=test_scan_nested_worktree_without_git_file_is_kept wt
  new_repo nogitfile
  exclude "$REPO" nested/
  wt="$REPO/nested/wt"
  merged_worktree "$REPO" done "$wt"
  mv "$wt/.git" "$TEST_ROOT/nogitfile-dotgit"
  eq "$t: fixture, git answers for the enclosing repo" "$(git -C "$wt" rev-parse --show-toplevel)" "$REPO"
  reads_clean "$t" "$wt"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" check-failed
  eq "$t: branch kept" "$(v done)" keep
  eq "$t: branch has no command" "$(bq done .command)" null
}

test_scan_failed_rev_list_count_is_kept() {
  local t=test_scan_failed_rev_list_count_is_kept wt det dir="$TEST_ROOT/nocount-bin" n
  new_repo nocount
  wt="$TEST_ROOT/nocount-wt"
  det="$TEST_ROOT/nocount-det"
  merged_worktree "$REPO" done "$wt"
  merged_branch "$REPO" loose
  git -C "$REPO" worktree add -q --detach "$det" done
  failing_git "$dir" "rev-list --count"

  # Control: with a working git these are removable.
  scan "$REPO"
  eq "$t: control, branch is a candidate" "$(v loose)" candidate
  eq "$t: control, worktree is a candidate" "$(wv "$wt")" candidate
  eq "$t: control, detached worktree is a candidate" "$(wv "$det")" candidate

  PATH="$dir:$PATH" scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  for n in done loose; do
    kept "$t: branch $n" bq "$n" check-failed
  done
  kept "$t: worktree" wq "$wt" check-failed
  kept "$t: detached worktree" wq "$det" check-failed
}

# A broken .git file fails earlier, so only a stub reaches a failing status.
test_scan_failed_status_is_kept() {
  local t=test_scan_failed_status_is_kept wt dir="$TEST_ROOT/nostatus-bin"
  new_repo nostatus
  wt="$TEST_ROOT/nostatus-wt"
  merged_worktree "$REPO" done "$wt"
  failing_git "$dir" status

  PATH="$dir:$PATH" scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" check-failed
  eq "$t: branch kept" "$(v done)" keep
  eq "$t: branch has no command" "$(bq done .command)" null
}

# The caller's own top level is the inner repo, but it still stands in the
# worktree around it.
test_scan_caller_in_nested_repo_keeps_worktree() {
  local t=test_scan_caller_in_nested_repo_keeps_worktree wt sibling inner
  new_repo nestcaller
  wt="$TEST_ROOT/nestcaller-wt"
  sibling="$wt-2"
  inner="$wt/scratch/inner"
  exclude "$REPO" scratch/
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" sibling "$sibling"

  # Control: a path that only starts with the same characters is not inside it.
  run "$sibling" --repo "$REPO"
  eq "$t: control, candidate when the caller is in a sibling" "$(wv "$wt")" candidate

  mkdir -p "$inner"
  git init -q "$inner"
  reads_clean "$t" "$wt"

  run "$inner" --repo "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" current-worktree
  eq "$t: branch kept" "$(v done)" keep
  eq "$t: branch has no command" "$(bq done .command)" null
}

test_scan_detached_caller_runs() {
  local t=test_scan_detached_caller_runs wt
  new_repo detached
  wt="$TEST_ROOT/detached-wt"
  merged_branch "$REPO" done
  git -C "$REPO" worktree add -q --detach "$wt" done

  run "$wt"

  eq "$t: linked worktree, exit 0" "$RC" 0
  kept "$t: linked worktree, caller" wq "$wt" current-worktree

  git -C "$REPO" switch -q --detach
  run "$REPO"

  eq "$t: main checkout, exit 0" "$RC" 0
  eq "$t: main checkout, listed" "$(wq "$REPO" .kind)" worktree
  holds "$t: main checkout, never removable" \
    "all(.items[] | select(.kind != \"branch\" and .path == \"$REPO\"); .verdict == \"keep\" and .command == null)"
}

# --- which repo is scanned ----------------------------------------------------

# two_repos <prefix>: A has base main; B has base trunk and a branch merged into
# trunk only. Sets A and B.
two_repos() {
  new_repo "$1-a"
  A="$REPO"
  git -C "$A" branch only-in-a
  manifest "$A" 'base_branch: main'
  new_repo "$1-b"
  B="$REPO"
  git -C "$B" switch -q -c trunk
  merged_branch "$B" done trunk
  manifest "$B" 'base_branch: trunk'
  git -C "$B" switch -q main
}

test_scan_other_repo_uses_its_base() {
  local t=test_scan_other_repo_uses_its_base
  two_repos otherbase

  run "$A" --repo "$B"

  eq "$t: exit 0" "$RC" 0
  eq "$t: base is B's" "$(top .base)" trunk
  eq "$t: repo is B" "$(top .repo)" "$B"
  eq "$t: B's branch is judged against trunk" "$(v done)" candidate
  holds "$t: nothing from A is listed" '[.items[] | select(.name == "only-in-a")] == []'
}

test_scan_repo_flag_works_outside_a_repo() {
  local t=test_scan_repo_flag_works_outside_a_repo
  new_repo outside
  merged_branch "$REPO" done
  mkdir "$TEST_ROOT/outside-cwd"

  run "$TEST_ROOT/outside-cwd" --repo "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v done)" candidate
}

test_scan_inherited_git_env_is_ignored() {
  local t=test_scan_inherited_git_env_is_ignored
  two_repos gitenv

  GIT_DIR="$A/.git" GIT_WORK_TREE="$A" GIT_COMMON_DIR="$A/.git" run "$B" --repo "$B"

  eq "$t: exit 0" "$RC" 0
  eq "$t: repo is the one named" "$(top .repo)" "$B"
  eq "$t: its branch is listed" "$(v done)" candidate
  holds "$t: nothing from the GIT_DIR repo is listed" '[.items[] | select(.name == "only-in-a")] == []'
}

# --- report shape -------------------------------------------------------------

test_scan_report_follows_contract() {
  local t=test_scan_report_follows_contract wt
  new_repo contract
  wt="$TEST_ROOT/contract-wt"
  merged_branch "$REPO" zeta
  merged_worktree "$REPO" alpha "$wt"
  git -C "$REPO" branch mid

  scan "$REPO"

  holds "$t: top-level keys" 'keys == ["base","days","items","repo","warnings"]'
  holds "$t: days defaults to 30" '.days == 30'
  holds "$t: repo is the scanned root" ".repo == \"$REPO\""
  holds "$t: every warning names its source" \
    '(.warnings | type) == "array" and all(.warnings[]; test("^(remote|gh|lsof|git): "))'
  holds "$t: items are listed" '(.items | length) >= 5'
  holds "$t: item keys" 'all(.items[]; keys == ["command","conductor","id","kind","name","notes",
    "path","reasons","requires","restore","sha","status_check","tip_check","verdict"])'
  holds "$t: item values" 'all(.items[];
    (.kind == "worktree" or .kind == "branch" or .kind == "orphan")
    and (.verdict == "candidate" or .verdict == "keep")
    and (.sha | test("^[0-9a-f]{40}$"))
    and (.reasons | length) > 0 and (.notes | type) == "array"
    and .conductor == false and (.tip_check | type) == "string")'
  holds "$t: only candidates carry a command" \
    'all(.items[]; (.command != null) == (.verdict == "candidate"))'
  holds "$t: worktrees sort before branches, each by name" \
    '[.items[] | [(if .kind == "orphan" then 0 elif .kind == "worktree" then 1 else 2 end), .name]]
     | . == sort'
}

test_scan_days_is_reported() {
  local t=test_scan_days_is_reported
  new_repo days

  scan "$REPO" --days 7
  eq "$t: --days 7" "$(top .days)" 7

  scan "$REPO" --days 0
  eq "$t: --days 0 exit 0" "$RC" 0
  eq "$t: --days 0" "$(top .days)" 0

  # A guard against huge values must not reject a merely large one.
  scan "$REPO" --days 99999
  eq "$t: --days 99999" "$(top .days)" 99999
}

test_scan_repeat_gives_same_items() {
  local t=test_scan_repeat_gives_same_items first
  new_repo repeat
  merged_worktree "$REPO" done "$TEST_ROOT/repeat-wt"
  git -C "$REPO" branch fresh

  scan "$REPO"
  first="$(top '.items | tojson')"
  scan "$REPO"

  if [ -n "$first" ] && [ "$(top '.items | tojson')" = "$first" ]; then
    pass "$t: two runs agree"
  else
    fail "$t: two runs agree (rc=$RC, stderr: $ERR)"
  fi
}

# --- read only ----------------------------------------------------------------

# snapshot <repo> <dir>...: branches, stashes, worktree entries, then a checksum
# of every file and index in each dir. Runs no command that refreshes an index.
snapshot() {
  local repo="$1" d
  shift
  git -C "$repo" for-each-ref --format='%(refname) %(objectname)' refs/heads
  git -C "$repo" stash list --format='%H %gs'
  git -C "$repo" worktree list --porcelain
  for d in "$@"; do
    find "$d" -name .git -prune -o -type f -exec cksum {} + | sort -k 3
    cksum "$(git -C "$d" rev-parse --path-format=absolute --git-path index)"
  done
}

test_scan_changes_nothing() {
  local t=test_scan_changes_nothing clean dirty gone before after
  new_repo readonly
  clean="$TEST_ROOT/readonly-clean"
  dirty="$TEST_ROOT/readonly-dirty"
  gone="$TEST_ROOT/readonly-gone"
  merged_branch "$REPO" done
  merged_worktree "$REPO" clean "$clean"
  merged_worktree "$REPO" dirty "$dirty"
  merged_worktree "$REPO" gone "$gone"
  add_origin "$REPO"
  echo stashed >> "$REPO/file"
  git -C "$REPO" stash push -q
  echo change >> "$dirty/file"
  echo new > "$dirty/untracked"
  mv "$gone" "$gone-moved"
  # A stale stat makes a plain "git status" rewrite the index.
  touch -t 202001010000 "$clean/file"
  before="$(snapshot "$REPO" "$REPO" "$clean" "$dirty")"

  scan "$REPO"

  after="$(snapshot "$REPO" "$REPO" "$clean" "$dirty")"
  eq "$t: the scan ran" "$RC" 0
  if [ "$before" = "$after" ]; then
    pass "$t: branches, stashes, worktrees, files and indexes are unchanged"
  else
    fail "$t: branches, stashes, worktrees, files and indexes are unchanged"
    diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed 's/^/    /'
  fi
}

# --- local blockers and orphans -----------------------------------------------

test_scan_unpushed_commits_are_kept() {
  local t=test_scan_unpushed_commits_are_kept wt
  new_repo unpushed
  wt="$TEST_ROOT/unpushed-wt"
  merged_branch "$REPO" done
  add_origin "$REPO"
  git -C "$REPO" switch -q -c wip
  commit_on "$REPO" "never pushed"
  git -C "$REPO" switch -q main
  git -C "$REPO" worktree add -q -b wip-in-worktree "$wt" main
  commit_on "$wt" "never pushed from a worktree"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: branch" bq wip unsaved-commits
  kept "$t: worktree" wq "$wt" unsaved-commits
  kept "$t: its branch" bq wip-in-worktree unsaved-commits
  has "$t: its branch follows the worktree" "$(r wip-in-worktree)" worktree-kept
  eq "$t: control, a merged branch has nothing unsaved" "$(v done)" candidate
}

test_scan_detached_unmerged_is_kept() {
  local t=test_scan_detached_unmerged_is_kept here gone
  new_repo detunmerged
  here="$TEST_ROOT/detunmerged-here"
  gone="$TEST_ROOT/detunmerged-gone"
  git -C "$REPO" worktree add -q --detach "$here" main
  commit_on "$here" "only copy, directory present"
  git -C "$REPO" worktree add -q --detach "$gone" main
  commit_on "$gone" "only copy, directory missing"
  mv "$gone" "$gone-moved"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: present" wq "$here" unsaved-commits
  kept "$t: missing" oq "$gone" unsaved-commits
}

test_scan_detached_merged_is_candidate() {
  local t=test_scan_detached_merged_is_candidate wt
  new_repo detmerged
  wt="$TEST_ROOT/detmerged-wt"
  merged_branch "$REPO" done
  git -C "$REPO" worktree add -q --detach "$wt" done

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(wv "$wt")" candidate
  eq "$t: reasons" "$(wr "$wt")" merged
  words "$t: command" "$(wq "$wt" .command)" git -C "$REPO" worktree remove "$wt"
}

test_scan_skip_worktree_edit_is_kept() {
  local t=test_scan_skip_worktree_edit_is_kept skip assume sparse wt
  local cfg="cfg/local settings.yml"
  new_repo hidden
  skip="$TEST_ROOT/hidden-skip"
  assume="$TEST_ROOT/hidden-assume"
  sparse="$TEST_ROOT/hidden-sparse"
  put "$REPO/$cfg" original
  put "$REPO/docs/guide" original
  git -C "$REPO" add cfg docs
  git -C "$REPO" commit -q -m "add config and docs"
  merged_worktree "$REPO" skip "$skip"
  merged_worktree "$REPO" assume "$assume"
  merged_worktree "$REPO" sparse "$sparse"
  git -C "$skip" update-index --skip-worktree "$cfg"
  git -C "$assume" update-index --assume-unchanged "$cfg"
  echo "only copy" >> "$skip/$cfg"
  echo "only copy" >> "$assume/$cfg"
  git -C "$sparse" sparse-checkout set --no-cone '/*' '!/docs/'
  reads_clean "$t" "$skip"
  reads_clean "$t" "$assume"
  eq "$t: fixture, the sparse file is skip-worktree and absent" \
    "$(git -C "$sparse" ls-files -v docs/guide) $([ -e "$sparse/docs/guide" ] || echo absent)" \
    "S docs/guide absent"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  for wt in "$skip" "$assume"; do
    kept "$t: ${wt##*/}" wq "$wt" hidden-edits
    noted "$t: ${wt##*/}" "$wt" "$cfg"
  done
  eq "$t: skip-worktree, branch kept" "$(v skip)" keep
  eq "$t: a file absent by sparse checkout does not block" "$(wv "$sparse")" candidate
  eq "$t: sparse worktree reasons" "$(wr "$sparse")" merged
}

test_scan_unique_ignored_file_is_kept() {
  local t=test_scan_unique_ignored_file_is_kept f wt n=0
  new_repo uniqueignored
  exclude "$REPO" .env .context/
  put "$REPO/.env" "main's value"
  set -- .env .context/notes.md .context/build/notes.md
  for f in "$@"; do
    n=$((n + 1))
    wt="$TEST_ROOT/uniqueignored-$n"
    merged_worktree "$REPO" "done-$n" "$wt"
    put "$wt/$f"
    reads_clean "$t" "$wt"
  done

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  n=0
  for f in "$@"; do
    n=$((n + 1))
    wt="$TEST_ROOT/uniqueignored-$n"
    kept "$t: $f" wq "$wt" ignored-files
    noted "$t: $f" "$wt" "$f"
    eq "$t: $f, branch kept" "$(v "done-$n")" keep
  done
}

test_scan_harmless_ignored_is_candidate() {
  local t=test_scan_harmless_ignored_is_candidate wt
  new_repo harmless
  wt="$TEST_ROOT/harmless-wt"
  put "$REPO/pkg/package.json" '{}'
  git -C "$REPO" add pkg
  git -C "$REPO" commit -q -m "add package"
  exclude "$REPO" .env link .context/ node_modules/ dist/
  put "$REPO/.env" shared
  merged_worktree "$REPO" done "$wt"
  ln -s "$REPO/file" "$wt/link"
  put "$wt/.env" shared
  put "$wt/.context/tmp/x"
  put "$wt/node_modules/x"
  put "$wt/pkg/dist/x"
  eq "$t: fixture, git ignores all five" \
    "$(git -C "$wt" ls-files --others --ignored --exclude-standard | LC_ALL=C sort | tr '\n' ' ')" \
    ".context/tmp/x .env link node_modules/x pkg/dist/x "

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(wv "$wt")" candidate
  eq "$t: reasons" "$(wr "$wt")" merged
  eq "$t: branch is a candidate" "$(v done)" candidate
}

test_scan_ambiguous_ignored_is_kept() {
  local t=test_scan_ambiguous_ignored_is_kept data named
  new_repo ambiguous
  data="$TEST_ROOT/ambiguous-data"
  named="$TEST_ROOT/ambiguous-named"
  exclude "$REPO" target/ build
  merged_worktree "$REPO" data "$data"
  merged_worktree "$REPO" named "$named"
  put "$data/data/target/labels.csv"
  put "$named/build"
  reads_clean "$t" "$data"
  reads_clean "$t" "$named"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: target below data" wq "$data" ignored-files
  noted "$t: target below data" "$data" data/target/labels.csv
  kept "$t: a file named build" wq "$named" ignored-files
  noted "$t: a file named build" "$named" build
}

test_scan_nested_repo_is_kept() {
  local t=test_scan_nested_repo_is_kept wt deps
  new_repo nestedrepo
  wt="$TEST_ROOT/nestedrepo-wt"
  deps="$TEST_ROOT/nestedrepo-deps"
  exclude "$REPO" scratch/ node_modules/
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" deps "$deps"
  git init -q "$wt/scratch/inner"
  git init -q "$deps/node_modules/dep"
  reads_clean "$t" "$wt"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" nested-repo
  noted "$t" "$wt" scratch/inner
  eq "$t: branch kept" "$(v done)" keep
  eq "$t: a repo under node_modules does not block" "$(wv "$deps")" candidate
}

# The branch is merged, and HEAD is detached while the rebase is stopped, so
# nothing but the rebase state says the branch is still in use.
test_scan_rebase_in_progress_is_kept() {
  local t=test_scan_rebase_in_progress_is_kept wt
  new_repo rebasing
  wt="$TEST_ROOT/rebasing-wt"
  merged_worktree "$REPO" done "$wt"
  git -C "$wt" rebase -q --force-rebase --exec false HEAD~1 > /dev/null 2>&1
  eq "$t: fixture, a rebase is stopped" \
    "$([ -d "$(git -C "$wt" rev-parse --git-path rebase-merge)" ] && echo stopped)" stopped
  eq "$t: fixture, HEAD is detached" "$(git -C "$wt" symbolic-ref -q HEAD || echo detached)" detached
  reads_clean "$t" "$wt"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: worktree" wq "$wt" operation-in-progress
  kept "$t: branch being rebased" bq done operation-in-progress

  mv "$wt" "$wt-moved"
  scan "$REPO"
  kept "$t: orphan" oq "$wt" operation-in-progress
  kept "$t: branch of the orphan" bq done operation-in-progress
}

test_scan_stash_keeps_branch() {
  local t=test_scan_stash_keeps_branch n
  new_repo stash
  merged_branch "$REPO" plain
  merged_branch "$REPO" custom
  merged_branch "$REPO" elsewhere
  git -C "$REPO" branch cust elsewhere

  # By message alone: each branch is moved off its stash's base afterwards.
  for n in plain custom; do
    git -C "$REPO" switch -q "$n"
    echo "$n" >> "$REPO/file"
    if [ "$n" = custom ]; then
      git -C "$REPO" stash push -q -m "half done"
    else
      git -C "$REPO" stash push -q
    fi
    git -C "$REPO" switch -q main
    git -C "$REPO" branch -f "$n" elsewhere
  done

  # By base commit alone: the message keeps the old name. The stash sits on the
  # branch's first commit, not on its tip.
  for n in merged unmerged; do
    git -C "$REPO" switch -q -c "old-$n" main
    commit_on "$REPO" "first on $n"
    echo "$n" >> "$REPO/file"
    git -C "$REPO" stash push -q
    commit_on "$REPO" "second on $n"
    git -C "$REPO" switch -q main
    git -C "$REPO" branch -m "old-$n" "new-$n"
  done
  git -C "$REPO" merge -q --no-ff -m "merge new-merged" new-merged
  eq "$t: fixture, four stashes" "$(git -C "$REPO" stash list | grep -c .)" 4

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: 'WIP on' message" bq plain stash
  kept "$t: 'On' message" bq custom stash
  kept "$t: base commit, merged and renamed" bq new-merged stash
  kept "$t: base commit, unmerged and renamed" bq new-unmerged stash
  eq "$t: a branch no stash names or starts from is a candidate" "$(v elsewhere)" candidate
  eq "$t: part of a stashed name does not match" "$(v cust)" candidate
}

test_scan_process_cwd_keeps_worktree() {
  local t=test_scan_process_cwd_keeps_worktree wt dir="$TEST_ROOT/mutelsof-bin" seen=""
  new_repo proccwd
  wt="$TEST_ROOT/proccwd-wt"
  merged_worktree "$REPO" done "$wt"
  mkdir "$wt/sub" "$dir"

  # An lsof that answers nothing: the scan has to say it could not check.
  printf '#!/bin/sh\nexit 1\n' > "$dir/lsof"
  chmod +x "$dir/lsof"
  PATH="$dir:$PATH" scan "$REPO"
  eq "$t: unusable lsof, exit 0" "$RC" 0
  holds "$t: unusable lsof, warning" 'any(.warnings[]; startswith("lsof: "))'

  if ! command -v lsof > /dev/null 2>&1; then
    echo "  [SKIP] $t: lsof is not installed"
    return
  fi
  scan "$REPO"
  eq "$t: control, candidate with no process inside" "$(wv "$wt")" candidate

  (cd "$wt/sub" && exec sleep 60) > /dev/null 2>&1 &
  SLEEPER=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    seen="$(lsof -a -p "$SLEEPER" -d cwd -Fn 2> /dev/null | grep -x "n$wt/sub")" && break
    sleep 1
  done
  eq "$t: fixture, lsof sees the process inside" "$seen" "n$wt/sub"
  scan "$REPO"
  kill "$SLEEPER"
  wait "$SLEEPER" 2> /dev/null
  SLEEPER=""

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" in-use
  eq "$t: branch kept" "$(v done)" keep
}

test_scan_in_use_flag_keeps_worktree() {
  local t=test_scan_in_use_flag_keeps_worktree wt sibling linked
  new_repo inuse
  wt="$TEST_ROOT/inuse-wt"
  sibling="$wt-2"
  linked="$TEST_ROOT/inuse-linked"
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" sibling "$sibling"
  merged_worktree "$REPO" linked "$linked"
  mkdir "$wt/sub"
  ln -s "$linked" "$TEST_ROOT/inuse-symlink"

  scan "$REPO" --in-use "$wt/sub" --in-use "$TEST_ROOT/inuse-symlink"

  eq "$t: exit 0" "$RC" 0
  kept "$t: path below the root" wq "$wt" in-use
  eq "$t: its branch kept" "$(v done)" keep
  kept "$t: path through a symlink" wq "$linked" in-use
  eq "$t: a sibling with the same prefix is not in use" "$(wv "$sibling")" candidate

  scan "$REPO" --in-use
  check_error "$t: --in-use without a value" 2
}

test_scan_missing_worktree_is_orphan() {
  local t=test_scan_missing_worktree_is_orphan wt sha id
  new_repo orphan
  wt="$TEST_ROOT/gone wt's"
  merged_worktree "$REPO" done "$wt"
  sha="$(sha_of "$REPO" done)"
  id="orphan:$wt@$(short12 "$sha")"
  mv "$wt" "$TEST_ROOT/orphan-moved"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(oq "$wt" .verdict)" candidate
  eq "$t: reasons" "$(oq "$wt" '.reasons | join(",")')" directory-missing
  noted "$t" "$wt" "directory missing: it may have been moved or be on a disk that is not mounted" oq
  eq "$t: id" "$(oq "$wt" .id)" "$id"
  eq "$t: sha" "$(oq "$wt" .sha)" "$sha"
  eq "$t: no status_check" "$(oq "$wt" .status_check)" null
  words "$t: command" "$(oq "$wt" .command)" git -C "$REPO" worktree remove "$wt"
  words "$t: tip_check" "$(oq "$wt" .tip_check)" git -C "$REPO" worktree list --porcelain
  eq "$t: not also listed as a worktree" "$(wq "$wt" .id)" ""
  eq "$t: branch is a candidate" "$(v done)" candidate
  eq "$t: branch requires the orphan first" "$(bq done .requires)" "$id"

  # A chat that ran in the gone directory still counts for its branch.
  local path
  ln -s "$TEST_ROOT" "$TEST_ROOT/orphan-link"
  scan "$REPO" --days 1
  eq "$t: control, no chat time, the branch is idle" "$(r done)" merged,idle
  for path in "$wt" "$wt/sub" "$TEST_ROOT/orphan-link/${wt##*/}"; do
    scan "$REPO" --days 1 --last-active "$(iso_ago 3600)" "$path"

    eq "$t: chat in $path, exit 0" "$RC" 0
    eq "$t: chat in $path, the branch is not idle" "$(r done)" merged
    eq "$t: chat in $path, the entry is still a candidate" "$(oq "$wt" .verdict)" candidate
  done
}

test_scan_orphan_with_staged_change_is_kept() {
  local t=test_scan_orphan_with_staged_change_is_kept wt
  new_repo orphanstaged
  wt="$TEST_ROOT/orphanstaged-wt"
  merged_worktree "$REPO" done "$wt"
  put "$wt/added"
  git -C "$wt" add added
  mv "$wt" "$wt-moved"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: orphan" oq "$wt" dirty
  noted "$t: orphan" "$wt" "directory missing: it may have been moved or be on a disk that is not mounted" oq
  kept "$t: branch" bq done worktree-kept
}

test_scan_locked_missing_worktree_is_kept() {
  local t=test_scan_locked_missing_worktree_is_kept wt
  new_repo orphanlocked
  wt="$TEST_ROOT/orphanlocked-wt"
  merged_worktree "$REPO" done "$wt"
  git -C "$REPO" worktree lock "$wt"
  mv "$wt" "$wt-moved"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: orphan" oq "$wt" locked
  noted "$t: orphan" "$wt" "directory missing: it may have been moved or be on a disk that is not mounted" oq
  kept "$t: branch" bq done worktree-kept
}

test_scan_branch_of_kept_worktree_is_kept() {
  local t=test_scan_branch_of_kept_worktree_is_kept wt
  new_repo keptbranch
  wt="$TEST_ROOT/keptbranch-wt"
  exclude "$REPO" .env
  merged_worktree "$REPO" done "$wt"
  put "$wt/.env"

  scan "$REPO"

  eq "$t: worktree kept" "$(wv "$wt")" keep
  kept "$t: branch" bq done worktree-kept
  eq "$t: the worktree is its only blocker" "$(r done)" worktree-kept
}

test_scan_missing_commit_object_keeps_only_that_branch() {
  local t=test_scan_missing_commit_object_keeps_only_that_branch
  new_repo missingobject
  merged_branch "$REPO" done
  put "$REPO/.git/refs/heads/broken" 1111111111111111111111111111111111111111
  eq "$t: fixture, the commit is not there" \
    "$(git -C "$REPO" cat-file -e 'refs/heads/broken^{commit}' > /dev/null 2>&1 || echo missing)" missing

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: broken branch" bq broken check-failed
  eq "$t: a merged branch is still a candidate" "$(v done)" candidate
  eq "$t: main is still kept" "$(v main)" keep
}

# packed-refs still holds the merged tip, so a scan that cannot see the newer
# loose ref would offer the branch for deletion.
test_scan_unreadable_refs_dir_never_yields_candidate() {
  local t=test_scan_unreadable_refs_dir_never_yields_candidate dir mode old
  new_repo sealedrefs
  merged_branch "$REPO" topic/x
  old="$(sha_of "$REPO" topic/x)"
  git -C "$REPO" pack-refs --all
  git -C "$REPO" switch -q topic/x
  commit_on "$REPO" "only copy"
  git -C "$REPO" switch -q main
  eq "$t: fixture, packed-refs holds the old tip" \
    "$(grep -c "^$old refs/heads/topic/x\$" "$REPO/.git/packed-refs")" 1

  scan "$REPO"
  kept "$t: control, readable" bq topic/x unsaved-commits

  for dir in refs/heads/topic refs/heads; do
    for mode in 000 111 444; do
      chmod "$mode" "$REPO/.git/$dir"
      if [ "$mode" = 000 ] && ls "$REPO/.git/$dir" > /dev/null 2>&1; then
        chmod 755 "$REPO/.git/$dir"
        echo "  [SKIP] $t: a mode 000 directory is still readable (running as root?)"
        return
      fi
      scan "$REPO"
      chmod 755 "$REPO/.git/$dir"

      check_error "$t: $dir mode $mode" 1
      eq "$t: $dir mode $mode, says it cannot read" \
        "$(grep -c '^stale-scan: cannot read ' "$TEST_ROOT/run.err")" 1
    done
  done
}

# Missing and unreachable look alike to a plain "-d" test.
test_scan_unreadable_worktree_parent_is_check_failed() {
  local t=test_scan_unreadable_worktree_parent_is_check_failed parent wt
  new_repo sealedparent
  parent="$TEST_ROOT/sealedparent-dir"
  wt="$parent/wt"
  mkdir "$parent"
  merged_worktree "$REPO" done "$wt"
  chmod 000 "$parent"
  if ls "$parent" > /dev/null 2>&1; then
    chmod 755 "$parent"
    echo "  [SKIP] $t: a mode 000 directory is still readable (running as root?)"
    return
  fi

  scan "$REPO"
  chmod 755 "$parent"

  eq "$t: exit 0" "$RC" 0
  kept "$t: worktree" wq "$wt" check-failed
  eq "$t: not listed as an orphan" "$(oq "$wt" .id)" ""
  eq "$t: branch kept" "$(v done)" keep
  eq "$t: branch has no command" "$(bq done .command)" null
}

# submodule_worktree <name>: a repo with a submodule at vendor/lib and a merged
# worktree for "done" at WT, the submodule not initialized there.
submodule_worktree() {
  local source
  new_repo "$1-source"
  source="$REPO"
  new_repo "$1"
  WT="$TEST_ROOT/$1-wt"
  git -C "$REPO" -c protocol.file.allow=always submodule --quiet add "$source" vendor/lib
  git -C "$REPO" commit -q -m "add submodule"
  merged_worktree "$REPO" done "$WT"
}

# "worktree remove" deletes the admin directory, and the submodule's git data in it.
test_scan_worktree_with_submodule_data_is_kept() {
  local t=test_scan_worktree_with_submodule_data_is_kept here wt
  submodule_worktree moddata
  here="$TEST_ROOT/moddata-deinit"
  merged_worktree "$REPO" deinit "$here"
  for wt in "$WT" "$here"; do
    git -C "$wt" -c protocol.file.allow=always submodule --quiet update --init
  done
  commit_on "$WT/vendor/lib" "only copy"
  mv "$WT" "$WT-moved"
  git -C "$here" submodule --quiet deinit vendor/lib
  reads_clean "$t" "$here"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: missing" oq "$WT" nested-repo
  noted "$t: missing" "$WT" modules oq
  kept "$t: after deinit" wq "$here" nested-repo
}

test_scan_uninitialized_submodule_with_files_is_kept() {
  local t=test_scan_uninitialized_submodule_with_files_is_kept
  submodule_worktree uninit
  scan "$REPO"
  eq "$t: control, candidate while the directory is empty" "$(wv "$WT")" candidate
  put "$WT/vendor/lib/notes"
  reads_clean "$t" "$WT"

  scan "$REPO"

  kept "$t" wq "$WT" nested-repo
  noted "$t" "$WT" vendor/lib
}

test_scan_commit_only_on_worktree_ref_is_kept() {
  local t=test_scan_commit_only_on_worktree_ref_is_kept here gone wt
  new_repo wtref
  here="$TEST_ROOT/wtref-here"
  gone="$TEST_ROOT/wtref-gone"
  merged_worktree "$REPO" here "$here"
  merged_worktree "$REPO" gone "$gone"
  for wt in "$here" "$gone"; do
    git -C "$wt" update-ref refs/worktree/keep "$(git -C "$wt" commit-tree -p HEAD -m "${wt##*/}" 'HEAD^{tree}')"
  done
  mv "$gone" "$gone-moved"

  scan "$REPO"

  kept "$t: present" wq "$here" unsaved-commits
  kept "$t: missing" oq "$gone" unsaved-commits
}

# lsof prints a newline in a path as backslash-n. The scan gets its own process
# group, so a hang fails the case and every process it left is killed.
test_scan_newline_in_process_cwd_keeps_worktree() {
  local t=test_scan_newline_in_process_cwd_keeps_worktree wt dir="$TEST_ROOT/nllsof-bin" n=0
  new_repo nlcwd
  wt="$TEST_ROOT/nlcwd-wt"
  merged_worktree "$REPO" done "$wt"
  mkdir "$dir"
  printf 'p1\nfcwd\nn%s\n' "$wt/a\\nb" > "$dir/out"
  printf '#!/bin/sh\nexec cat "%s"\n' "$dir/out" > "$dir/lsof"
  chmod +x "$dir/lsof"

  set -m
  (PATH="$dir:$PATH"; scan "$REPO"; exit "$RC") &
  SLEEPER=-$!
  set +m
  while [ "$n" -lt 30 ] && kill -0 -- "$SLEEPER" 2> /dev/null; do sleep 1; n=$((n + 1)); done
  kill -KILL -- "$SLEEPER" 2> /dev/null
  wait "${SLEEPER#-}" 2> /dev/null
  RC=$? SLEEPER="" OUT="$(cat "$TEST_ROOT/run.out")" ERR="$(cat "$TEST_ROOT/run.err")"

  eq "$t: exit 0 within 30s" "$RC" 0
  eq "$t: worktree kept" "$(wv "$wt")" keep
}

test_scan_bisect_in_progress_is_kept() {
  local t=test_scan_bisect_in_progress_is_kept wt n
  new_repo bisecting
  wt="$TEST_ROOT/bisecting-wt"
  git -C "$REPO" switch -q -c done
  for n in one two three; do commit_on "$REPO" "$n"; done
  git -C "$REPO" switch -q main
  git -C "$REPO" merge -q --no-ff -m "merge done" done
  git -C "$REPO" worktree add -q "$wt" done
  git -C "$wt" bisect start done done~3 > /dev/null 2>&1
  eq "$t: fixture, HEAD is detached" "$(git -C "$wt" symbolic-ref -q HEAD || echo detached)" detached
  reads_clean "$t" "$wt"

  scan "$REPO"

  kept "$t: worktree" wq "$wt" operation-in-progress
  kept "$t: branch being bisected" bq done operation-in-progress
}

test_scan_missing_worktree_with_failed_check_is_kept() {
  local t=test_scan_missing_worktree_with_failed_check_is_kept wt
  new_repo orphanfailed
  wt="$TEST_ROOT/orphanfailed-wt"
  merged_worktree "$REPO" done "$wt"
  mv "$wt" "$wt-moved"
  put "$REPO/.git/worktrees/${wt##*/}/index" garbage

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: orphan" oq "$wt" check-failed
}

# --- remote, PR, squash and age evidence --------------------------------------

# A working gh, seen only through gh_scan or an explicit PATH: it answers the
# three calls the scan may make from files in $GH_DIR, logs each with its cwd,
# and records any other call.
mkdir "$TEST_ROOT/ghbin"
cat > "$TEST_ROOT/ghbin/gh" << 'EOF'
#!/bin/sh
case "$*" in
  "pr list --state open --limit 1000 --json headRefName") answer=open ;;
  # A call with GH_REPO set answers from its own files: <answer>-pinned.
  "pr list --state closed --limit 1000 --json number,headRefName,headRefOid,state") answer=closed ;;
  "api repos/{owner}/{repo}/branches?protected=true&per_page=100") answer=protected ;;
  *)
    echo "stub gh: unknown call: $*" >&2
    echo "$*" >> "$GH_DIR/unknown.log"
    exit 97
    ;;
esac
echo "$answer $(pwd -P)${GH_REPO:+ GH_REPO=$GH_REPO}" >> "$GH_DIR/calls.log"
file="$answer${GH_REPO:+-pinned}"
# <file>.fail: the call fails, with that file on stderr.
if [ -f "$GH_DIR/$file.fail" ]; then
  cat "$GH_DIR/$file.fail" >&2
  exit 1
fi
cat "$GH_DIR/$file.json"
EOF
chmod +x "$TEST_ROOT/ghbin/gh"

# gh_fixtures <name>: empty listings for that gh. Sets and exports GH_DIR.
gh_fixtures() {
  local f
  export GH_DIR="$TEST_ROOT/$1-gh"
  mkdir "$GH_DIR"
  for f in open closed protected open-pinned closed-pinned protected-pinned; do
    echo '[]' > "$GH_DIR/$f.json"
  done
}

# github_origin <repo> <url>...: a local bare origin that git config names by the
# first URL; insteadOf turns each of them back into the local path.
github_origin() {
  local repo="$1" url
  add_origin "$repo"
  git -C "$repo" config remote.origin.url "$2"
  shift
  for url in "$@"; do git -C "$repo" config --add "url.$repo-origin.git.insteadOf" "$url"; done
}

# gh_scan <repo> [args...]: a scan that sees the working gh.
gh_scan() {
  PATH="$TEST_ROOT/ghbin:$PATH" scan "$@"
  [ ! -e "$GH_DIR/unknown.log" ] || fail "stub gh: unknown call ($(cat "$GH_DIR/unknown.log"))"
}

# pr_json <number> <head-name> <head-sha> <MERGED|CLOSED>
pr_json() { printf '{"number":%s,"headRefName":"%s","headRefOid":"%s","state":"%s"}' "$@"; }

# warned <label> <source>, unwarned <label> <source>
warned() { holds "$1: $2 warning" "any(.warnings[]; startswith(\"$2:\"))"; }
unwarned() { holds "$1: no $2 warning" "all(.warnings[]; startswith(\"$2:\") | not)"; }

# own_branch <repo> <name>: one empty commit of its own on top of main.
own_branch() {
  git -C "$1" switch -q -c "$2" main
  commit_on "$1" "work on $2"
  git -C "$1" switch -q main
}

# commit_file <repo> <branch> <file> <content>: commit it there, escapes expanded.
commit_file() {
  git -C "$1" switch -q "$2"
  printf '%b\n' "$4" > "$1/$3"
  git -C "$1" add "$3"
  git -C "$1" commit -q -m "change $3 on $2"
}

# squash_merged <repo> <name>: the branch adds a file of its name, and main gets
# the same change as one new commit under another message.
squash_merged() {
  git -C "$1" switch -q -c "$2" main
  commit_file "$1" "$2" "$2" "work on $2"
  git -C "$1" switch -q main
  git -C "$1" merge -q --squash "$2" > /dev/null
  git -C "$1" commit -q -m "squash $2"
}

# gone_upstream <repo> <branch>: as after its remote branch was deleted: an
# upstream and a remote-tracking ref, and no such branch on origin.
gone_upstream() {
  git -C "$1" update-ref "refs/remotes/origin/$2" "refs/heads/$2"
  git -C "$1" config "branch.$2.remote" origin
  git -C "$1" config "branch.$2.merge" "refs/heads/$2"
}

test_scan_squash_without_gh() {
  local t=test_scan_squash_without_gh
  new_repo squash
  squash_merged "$REPO" local-only

  scan "$REPO"
  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v local-only)" candidate
  eq "$t: reasons" "$(r local-only)" squash-merged
  warned "$t" gh

  commit_file "$REPO" main other later
  scan "$REPO"
  eq "$t: main changed another file, verdict" "$(v local-only)" candidate
  eq "$t: main changed another file, reasons" "$(r local-only)" squash-merged

  squash_merged "$REPO" pushed
  add_origin "$REPO"
  eq "$t: fixture, the branch is on the remote" \
    "$(git -C "$REPO" ls-remote --heads origin pushed | grep -c .)" 1
  scan "$REPO"
  eq "$t: still on the remote, verdict" "$(v pushed)" candidate
  eq "$t: still on the remote, reasons" "$(r pushed)" squash-merged
}

# Every branch is pushed, so a wrong squash match is all that could make one a
# candidate.
test_scan_squash_not_matched() {
  local t=test_scan_squash_not_matched n
  new_repo nosquash
  printf '\0base\n' > "$REPO/bin"
  printf 'x\nkept\n' > "$REPO/notes"
  echo 'notes merge=union' > "$REPO/.gitattributes"
  git -C "$REPO" add bin notes .gitattributes
  git -C "$REPO" commit -q -m "add fixtures"
  for n in conflict binary union reverted; do git -C "$REPO" branch "$n"; done
  commit_file "$REPO" conflict file theirs
  commit_file "$REPO" binary bin '\0theirs'
  commit_file "$REPO" union notes kept
  commit_file "$REPO" reverted scratch scratch
  git -C "$REPO" revert --no-edit HEAD > /dev/null
  commit_file "$REPO" main file ours
  commit_file "$REPO" main bin '\0ours'
  commit_file "$REPO" main notes 'y\nkept'
  squash_merged "$REPO" control
  add_origin "$REPO"
  eq "$t: fixture, the binary conflict prints main's tree" \
    "$(git -C "$REPO" merge-tree --write-tree main binary | head -n 1)" "$(sha_of "$REPO" 'main^{tree}')"
  eq "$t: fixture, the union merge drops the change and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main union; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: control, a real squash merge is found" "$(r control)" squash-merged
  for n in conflict binary union reverted; do
    eq "$t: $n kept" "$(v "$n")" keep
    eq "$t: $n has no evidence" "$(r "$n")" no-evidence
  done
}

# The union attribute is on the new name of a file the base renamed. A diff above
# diff.renameLimit does not list that rename, but merge-tree follows it under
# merge.renameLimit. Pushed, as above.
test_scan_squash_not_matched_rename_above_diff_limit() {
  local t=test_scan_squash_not_matched_rename_above_diff_limit
  new_repo renamelimit
  seq 1 30 > "$REPO/a"
  seq 101 130 > "$REPO/b"
  git -C "$REPO" add a b
  git -C "$REPO" commit -q -m "add fixtures"
  git -C "$REPO" branch topic
  commit_file "$REPO" topic a "$(seq 1 14; seq 16 30)"
  git -C "$REPO" switch -q main
  git -C "$REPO" mv a a2
  git -C "$REPO" mv b b2
  { seq 1 14; echo fifteen; seq 16 30; } > "$REPO/a2"
  echo appended >> "$REPO/b2"
  echo 'a2 merge=union' > "$REPO/.gitattributes"
  git -C "$REPO" add a2 b2 .gitattributes
  git -C "$REPO" commit -q -m "rename a and b"
  # Two renames: a limit of 1 still allows a single pair.
  git -C "$REPO" config diff.renameLimit 1
  git -C "$REPO" config merge.renameLimit 1000
  add_origin "$REPO"
  eq "$t: fixture, a diff lists the renames under a high limit" \
    "$(git -C "$REPO" -c diff.renameLimit=1000 diff --name-status -M main~1 main | grep -c '^R')" 2
  eq "$t: fixture, the diff limit drops them" \
    "$(git -C "$REPO" diff --name-status -M main~1 main 2> /dev/null | grep -c '^R')" 0
  eq "$t: fixture, the union merge drops the change and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no evidence" "$(r topic)" no-evidence
}

# merge-tree moves the added old/added into the renamed new/, where the driver
# settles the add/add collision with the base's content. Pushed, as above.
test_scan_squash_not_matched_directory_rename_merge_driver() {
  local t=test_scan_squash_not_matched_directory_rename_merge_driver
  new_repo dirrename
  mkdir "$REPO/old"
  seq 1 30 > "$REPO/old/seed"
  git -C "$REPO" add old/seed
  git -C "$REPO" commit -q -m "add fixtures"
  git -C "$REPO" branch topic
  commit_file "$REPO" topic old/added theirs
  git -C "$REPO" switch -q main
  git -C "$REPO" mv old new
  echo ours > "$REPO/new/added"
  echo 'new/added merge=ours' > "$REPO/.gitattributes"
  git -C "$REPO" add new/added .gitattributes
  git -C "$REPO" commit -q -m "rename old to new"
  git -C "$REPO" config merge.directoryRenames true
  git -C "$REPO" config merge.ours.driver true
  add_origin "$REPO"
  eq "$t: fixture, the merge drops the added file and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no evidence" "$(r topic)" no-evidence
}

# merge-tree follows x/sibling to z/ and pairs x/foo with z/foo, where the driver
# drops the change; a diff pairs x/foo with the closer w/foo. Pushed, as above.
test_scan_squash_not_matched_mispaired_rename_merge_driver() {
  local t=test_scan_squash_not_matched_mispaired_rename_merge_driver
  new_repo mispaired
  mkdir "$REPO/x"
  seq 1 100 > "$REPO/x/foo"
  echo sibling > "$REPO/x/sibling"
  git -C "$REPO" add x
  git -C "$REPO" commit -q -m "add fixtures"
  git -C "$REPO" branch topic
  commit_file "$REPO" topic x/foo "$(seq 1 49; echo changed; seq 51 100)"
  git -C "$REPO" switch -q main
  mkdir "$REPO/w" "$REPO/z"
  git -C "$REPO" mv x/sibling z/sibling
  git -C "$REPO" rm -q x/foo
  { seq 1 90; seq 901 910; } > "$REPO/z/foo"
  { seq 1 100; echo appended; } > "$REPO/w/foo"
  echo 'z/foo merge=ours' > "$REPO/.gitattributes"
  git -C "$REPO" add w/foo z/foo .gitattributes
  git -C "$REPO" commit -q -m "move x"
  git -C "$REPO" config merge.ours.driver true
  add_origin "$REPO"
  eq "$t: fixture, a diff pairs x/foo with w/foo" \
    "$(git -C "$REPO" diff-tree -r -M --name-status main~1 main | awk '$2 == "x/foo" { print $3 }')" w/foo
  eq "$t: fixture, the merge drops the change and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no evidence" "$(r topic)" no-evidence
}

# Without rename detection the branch's deletion of a matches main's side, though
# main still has the file as a2. Pushed, as above.
test_scan_squash_not_matched_deletion_of_renamed_file() {
  local t=test_scan_squash_not_matched_deletion_of_renamed_file
  new_repo hiddendelete
  seq 1 30 > "$REPO/a"
  git -C "$REPO" add a
  git -C "$REPO" commit -q -m "add fixtures"
  git -C "$REPO" switch -q -c topic
  git -C "$REPO" rm -q a
  git -C "$REPO" commit -q -m "delete a"
  git -C "$REPO" switch -q main
  git -C "$REPO" mv a a2
  git -C "$REPO" commit -q -m "rename a"
  git -C "$REPO" config merge.renames false
  add_origin "$REPO"
  eq "$t: fixture, the merge loses the deletion and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no evidence" "$(r topic)" no-evidence
}

# check-attr falls back to the index for a .gitattributes that is not on disk and
# merge-tree does not, so the root file's driver drops the branch's change.
# Pushed, as above.
test_scan_squash_not_matched_gitattributes_missing_from_disk() {
  local t=test_scan_squash_not_matched_gitattributes_missing_from_disk
  new_repo attrgone
  mkdir "$REPO/sub"
  seq 1 9 > "$REPO/sub/notes"
  echo 'notes merge=keepours' > "$REPO/.gitattributes"
  echo 'notes !merge' > "$REPO/sub/.gitattributes"
  git -C "$REPO" add .gitattributes sub
  git -C "$REPO" commit -q -m "add fixtures"
  git -C "$REPO" config merge.keepours.driver true
  git -C "$REPO" branch topic
  commit_file "$REPO" topic sub/notes "$(echo theirs; seq 2 9)"
  commit_file "$REPO" main sub/notes "$(seq 1 8; echo ours)"
  add_origin "$REPO"
  # Control: with the nested file on disk the merge keeps the branch's change.
  eq "$t: control, an intact checkout merges both changes" \
    "$(git -C "$REPO" merge-tree --write-tree main topic > /dev/null; echo "rc=$?")" "rc=0"
  eq "$t: control, that merge is not main's tree" \
    "$([ "$(git -C "$REPO" merge-tree --write-tree main topic)" != "$(sha_of "$REPO" 'main^{tree}')" ] && echo differs)" \
    differs
  mv "$REPO/sub/.gitattributes" "$TEST_ROOT/attrgone-moved"
  eq "$t: fixture, deleted from disk only" \
    "$(git -C "$REPO" status --porcelain --untracked-files=all)" " D sub/.gitattributes"
  eq "$t: fixture, check-attr still reads it from the index" \
    "$(git -C "$REPO" check-attr --all -- sub/notes; echo "rc=$?")" "rc=0"
  eq "$t: fixture, the merge drops the change and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no command" "$(bq topic .command)" null
  eq "$t: not squash-merged" "$(bq topic '.reasons | index("squash-merged")')" null
}

# The branches are not on the remote, so a candidate also shows that the PR
# waives unsaved-commits.
test_scan_pr_merged_and_pr_closed() {
  local t=test_scan_pr_merged_and_pr_closed n head number=0 list=""
  new_repo prstates
  add_origin "$REPO"
  gh_fixtures prstates
  for n in MERGED CLOSED; do
    own_branch "$REPO" "at-$n"
    own_branch "$REPO" "past-$n"
    head="$(sha_of "$REPO" "past-$n")"
    git -C "$REPO" switch -q "past-$n"
    commit_on "$REPO" "after the $n PR"
    git -C "$REPO" switch -q main
    list="$list$(pr_json $((number += 1)) "at-$n" "$(sha_of "$REPO" "at-$n")" "$n"),"
    list="$list$(pr_json $((number += 1)) "past-$n" "$head" "$n"),"
  done
  echo "[${list%,}]" > "$GH_DIR/closed.json"

  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: merged, verdict" "$(v at-MERGED)" candidate
  eq "$t: merged, reasons" "$(r at-MERGED)" pr-merged
  eq "$t: closed, verdict" "$(v at-CLOSED)" candidate
  eq "$t: closed, reasons" "$(r at-CLOSED)" pr-closed
  kept "$t: tip past a merged head" bq past-MERGED unsaved-commits
  kept "$t: tip past a closed head" bq past-CLOSED unsaved-commits
  unwarned "$t" gh
  unwarned "$t" remote
}

test_scan_tip_behind_pr_head() {
  local t=test_scan_tip_behind_pr_head head
  new_repo prbehind
  add_origin "$REPO"
  own_branch "$REPO" behind
  git -C "$REPO" push -q origin behind:refs/pull/7/head
  # Made in the bare repo, so the local one has never seen it.
  head="$(git -C "$REPO-origin.git" commit-tree -p refs/pull/7/head -m "added elsewhere" 'refs/pull/7/head^{tree}')"
  git -C "$REPO-origin.git" update-ref refs/pull/7/head "$head"
  eq "$t: fixture, the head is not local" \
    "$(git -C "$REPO" cat-file -e "$head" 2> /dev/null || echo missing)" missing
  gh_fixtures prbehind
  echo "[$(pr_json 7 behind "$head" MERGED)]" > "$GH_DIR/closed.json"

  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v behind)" candidate
  eq "$t: reasons" "$(r behind)" pr-merged
  eq "$t: the fetch writes no ref" "$(git -C "$REPO" for-each-ref refs/pull refs/remotes/pull)" ""
}

# The new branch is an ancestor of the old PR's head, but it is on main, so it is
# not one of the PR's commits.
test_scan_reused_name_is_not_pr_merged() {
  local t=test_scan_reused_name_is_not_pr_merged head
  new_repo reused
  add_origin "$REPO"
  head="$(git -C "$REPO" commit-tree -p main -m "the old PR" 'main^{tree}')"
  git -C "$REPO" branch feature
  own_branch "$REPO" control
  gh_fixtures reused
  echo "[$(pr_json 1 feature "$head" MERGED),$(pr_json 2 control "$(sha_of "$REPO" control)" MERGED)]" \
    > "$GH_DIR/closed.json"
  eq "$t: fixture, the branch is an ancestor of the head" \
    "$(git -C "$REPO" merge-base --is-ancestor feature "$head"; echo "rc=$?")" "rc=0"

  gh_scan "$REPO"

  eq "$t: control, the listing is read" "$(r control)" pr-merged
  eq "$t: verdict" "$(v feature)" keep
  eq "$t: reasons" "$(r feature)" no-evidence
}

test_scan_missing_reflog_uses_commit_date() {
  local t=test_scan_missing_reflog_uses_commit_date
  new_repo noreflog
  git -C "$REPO" branch unlogged
  git -C "$REPO" branch logged
  rm "$REPO/.git/logs/refs/heads/unlogged"

  scan "$REPO" --days 1
  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v unlogged)" candidate
  eq "$t: reasons" "$(r unlogged)" idle
  eq "$t: note" "$(bq unlogged '.notes | index("no-reflog") != null')" true
  eq "$t: a branch with a reflog has no such note" "$(bq logged '.notes | index("no-reflog")')" null

  # The commit is 2 days old, so a missing date read as 0 would still be idle.
  scan "$REPO" --days 30
  eq "$t: the commit date counts, verdict" "$(v unlogged)" keep
  eq "$t: the commit date counts, reasons" "$(r unlogged)" no-evidence
}

test_scan_default_from_remote_head() {
  local t=test_scan_default_from_remote_head
  new_repo remotehead
  git -C "$REPO" branch integration
  git -C "$REPO" switch -q integration
  merged_branch "$REPO" done integration
  git -C "$REPO" switch -q main
  add_origin "$REPO"
  git -C "$REPO-origin.git" symbolic-ref HEAD refs/heads/integration
  eq "$t: fixture, origin/HEAD is unset" \
    "$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD)" ""

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: base is the remote's HEAD branch, not local main" "$(top .base)" integration
  eq "$t: merged into it is a candidate" "$(v done)" candidate
}

test_scan_open_pr_is_kept() {
  local t=test_scan_open_pr_is_kept wt
  new_repo openpr
  wt="$TEST_ROOT/openpr-wt"
  merged_worktree "$REPO" done "$wt"
  gh_fixtures openpr
  gh_scan "$REPO"
  eq "$t: control, candidate with no open PR" "$(v done)" candidate

  echo '[{"headRefName":"done"}]' > "$GH_DIR/open.json"
  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: branch" bq done open-pr
  kept "$t: worktree" wq "$wt" open-pr
}

test_scan_only_copy_after_remote_delete() {
  local t=test_scan_only_copy_after_remote_delete
  new_repo onlycopy
  add_origin "$REPO"
  own_branch "$REPO" topic
  gone_upstream "$REPO" topic

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" bq topic unsaved-commits
  unwarned "$t" remote
}

test_scan_upstream_gone_but_on_other_remote_branch() {
  local t=test_scan_upstream_gone_but_on_other_remote_branch
  new_repo otherhead
  add_origin "$REPO"
  own_branch "$REPO" moved
  git -C "$REPO" push -q origin moved:other
  gone_upstream "$REPO" moved

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v moved)" candidate
  eq "$t: reasons" "$(r moved)" upstream-gone
}

test_scan_idle_pushed_branch() {
  local t=test_scan_idle_pushed_branch
  new_repo idlepushed
  own_branch "$REPO" pushed
  add_origin "$REPO"

  scan "$REPO" --days 1
  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(v pushed)" candidate
  eq "$t: reasons" "$(r pushed)" idle

  scan "$REPO" --days 99999
  eq "$t: --days 99999, verdict" "$(v pushed)" keep
  eq "$t: --days 99999, reasons" "$(r pushed)" no-evidence
}

test_scan_last_active_recent_suppresses_idle() {
  local t=test_scan_last_active_recent_suppresses_idle n recent
  local base="$TEST_ROOT/chat"
  new_repo chatrecent
  for n in linked below other below-2; do own_branch "$REPO" "$n"; done
  add_origin "$REPO"
  for n in linked below other below-2; do git -C "$REPO" worktree add -q "$base-$n" "$n"; done
  git -C "$REPO" worktree add -q --detach "$base-detached" main
  mkdir "$base-below/sub"
  ln -s "$base-linked" "$base-symlink"
  # 23 hours: inside one day by an hour.
  recent="$(iso_ago 82800)"

  scan "$REPO" --days 1
  for n in linked below detached; do
    has "$t: control, $n is idle without a chat time" "$(wr "$base-$n")" idle
  done

  scan "$REPO" --days 1 --last-active "$recent" "$base-symlink" \
    --last-active "${recent%Z}.123Z" "$base-below/sub" --last-active "$recent" "$base-detached"

  eq "$t: exit 0" "$RC" 0
  for n in linked below; do
    eq "$t: $n, worktree kept" "$(wv "$base-$n")" keep
    eq "$t: $n, no evidence" "$(wr "$base-$n")" no-evidence
    eq "$t: $n, branch kept" "$(v "$n")" keep
  done
  eq "$t: detached worktree is not idle" "$(wq "$base-detached" '.reasons | index("idle")')" null
  eq "$t: a worktree not named is still idle" "$(wv "$base-other")" candidate
  eq "$t: a sibling with the same prefix is still idle" "$(wv "$base-below-2")" candidate
}

test_scan_last_active_old_time_leaves_idle() {
  local t=test_scan_last_active_old_time_leaves_idle when wt="$TEST_ROOT/chatold-wt"
  new_repo chatold
  own_branch "$REPO" quiet
  add_origin "$REPO"
  git -C "$REPO" worktree add -q "$wt" quiet

  # 25 hours: past one day by an hour.
  for when in "$(iso_ago 90000)" 2000-01-01T00:00:00Z; do
    scan "$REPO" --days 1 --last-active "$when" "$wt"

    eq "$t: $when, exit 0" "$RC" 0
    eq "$t: $when, worktree is idle" "$(wr "$wt")" idle
    eq "$t: $when, branch is idle" "$(r quiet)" idle
  done
}

test_scan_last_active_repeated_newest_counts() {
  local t=test_scan_last_active_repeated_newest_counts recent old wt="$TEST_ROOT/chattwice-wt"
  new_repo chattwice
  own_branch "$REPO" quiet
  add_origin "$REPO"
  git -C "$REPO" worktree add -q "$wt" quiet
  mkdir "$wt/sub"
  recent="$(iso_ago 3600)"
  old=2000-01-01T00:00:00Z

  scan "$REPO" --days 1 --last-active "$recent" "$wt" --last-active "$old" "$wt/sub"
  eq "$t: recent first, worktree" "$(wr "$wt")" no-evidence
  eq "$t: recent first, branch" "$(v quiet)" keep

  scan "$REPO" --days 1 --last-active "$old" "$wt/sub" --last-active "$recent" "$wt"
  eq "$t: recent last, worktree" "$(wr "$wt")" no-evidence
  eq "$t: recent last, branch" "$(v quiet)" keep
}

test_scan_last_active_keeps_other_evidence() {
  local t=test_scan_last_active_keeps_other_evidence wt="$TEST_ROOT/chatmerged-wt"
  new_repo chatmerged
  merged_worktree "$REPO" done "$wt"

  scan "$REPO" --days 1 --last-active "$(iso_ago 60)" "$wt"

  eq "$t: exit 0" "$RC" 0
  eq "$t: verdict" "$(wv "$wt")" candidate
  eq "$t: merged, and not idle" "$(wr "$wt")" merged
  eq "$t: branch" "$(r done)" merged
}

test_scan_last_active_bad_value_exits_2() {
  local t=test_scan_last_active_bad_value_exits_2 bad
  local good=2026-01-01T10:00:00Z
  new_repo chatbad

  scan "$REPO" --last-active 2026-01-01T10:00:00.123456789Z "$REPO"
  eq "$t: control, a fraction is accepted" "$RC" 0

  for bad in "" yesterday 1767225600 2026-01-01 2026-01-01T10:00:00 2026-01-01T10:00:00+00:00 \
    "2026-01-01 10:00:00Z" 2026-01-01T10:00Z 2026-01-01T10:00:00.Z 2026-01-01T10:00:00z \
    "2026-01-01T10:00:00Z later" x2026-01-01T10:00:00Z; do
    scan "$REPO" --last-active "$bad" "$REPO"
    check_error "$t: time '$bad'" 2
  done
  scan "$REPO" --last-active
  check_error "$t: no time and no path" 2
  scan "$REPO" --last-active "$good"
  check_error "$t: no path" 2
  scan "$REPO" --last-active "$good" ""
  check_error "$t: empty path" 2
  scan "$REPO" --last-active "$REPO" "$good"
  check_error "$t: path before time" 2
}

test_scan_active_flag_exits_2() {
  local t=test_scan_active_flag_exits_2
  new_repo oldactive

  scan "$REPO" --active "$REPO"

  check_error "$t" 2
}

# A conversion that reads the time as local is off by the zone's offset, and one
# that mishandles DST by the DST step. The dates fall on both sides of the year.
test_scan_last_active_epoch_ignores_timezone() {
  local t=test_scan_last_active_epoch_ignores_timezone zone n
  local base="$TEST_ROOT/chattz"
  new_repo chattz
  for n in january july march unnamed; do git -C "$REPO" worktree add -q -b "$n" "$base-$n" main; done

  for zone in UTC America/New_York Europe/London Pacific/Auckland Australia/Lord_Howe Asia/Kolkata; do
    TZ="$zone" capture_scan "$REPO" \
      --last-active 2026-01-01T00:00:00Z "$base-january" \
      --last-active 2026-07-01T12:00:00Z "$base-july" \
      --last-active 2026-03-08T07:30:00Z "$base-march"

    eq "$t: $zone, exit 0" "$RC" 0
    eq "$t: $zone, January" "$(fact "$base-january" '.chat_at | floor')" 1767225600
    eq "$t: $zone, July" "$(fact "$base-july" '.chat_at | floor')" 1782907200
    eq "$t: $zone, a US DST change day" "$(fact "$base-march" '.chat_at | floor')" 1772955000
    eq "$t: $zone, no chat time is 0" "$(fact "$base-unnamed" .chat_at)" 0
    eq "$t: $zone, active is replaced" "$(fact "$base-unnamed" 'has("active")')" false
  done
}

# Exactly `days` old is idle and one second newer is not. The clock moves during a
# scan, so the captured facts are judged again with a chosen chat_at.
test_scan_verdict_chat_at_boundary() {
  local t=test_scan_verdict_chat_at_boundary offset want branch wt="$TEST_ROOT/chatedge-wt"
  new_repo chatedge
  own_branch "$REPO" quiet
  add_origin "$REPO"
  git -C "$REPO" worktree add -q "$wt" quiet
  capture_scan "$REPO" --days 1
  eq "$t: control, idle" "$(wr "$wt")" idle

  for offset in 0 1; do
    if [ "$offset" = 0 ]; then want=idle branch=idle; else want=no-evidence branch=worktree-kept; fi
    OUT="$(jq --arg p "$wt" --argjson o "$offset" \
      '(.now - .days * 86400 + $o) as $at | (.worktrees[] | select(.path == $p)).chat_at = $at' "$FACTS" \
      | jq -f "$(dirname "$SCAN")/stale-verdict.jq")"
    eq "$t: cutoff+$offset, worktree" "$(wr "$wt")" "$want"
    eq "$t: cutoff+$offset, branch" "$(r quiet)" "$branch"
  done
}

# The exported commit date is 2 days old and lands in the reflog, so the new
# worktree is added with the current one.
test_scan_new_worktree_is_kept() {
  local t=test_scan_new_worktree_is_kept wt log
  new_repo newwt
  wt="$TEST_ROOT/newwt-wt"
  merged_worktree "$REPO" older "$TEST_ROOT/newwt-older"
  merged_branch "$REPO" done
  GIT_COMMITTER_DATE="@$(date +%s) +0000" git -C "$REPO" worktree add -q "$wt" done
  log="$(git -C "$wt" rev-parse --path-format=absolute --git-path logs/HEAD)"
  eq "$t: fixture, the worktree reflog starts today" \
    "$(awk -v old="$FIXTURE_EPOCH" 'NR == 1 { sub(/^.*> /, ""); print ($1 > old + 86400) }' "$log")" 1

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: control, an older worktree is a candidate" "$(wv "$TEST_ROOT/newwt-older")" candidate
  kept "$t: worktree" wq "$wt" recent
  eq "$t: branch kept" "$(v done)" keep
}

test_scan_github_protected_branch_is_kept() {
  local t=test_scan_github_protected_branch_is_kept
  new_repo ghprotected
  merged_branch "$REPO" done
  gh_fixtures ghprotected
  gh_scan "$REPO"
  eq "$t: control, candidate while unprotected" "$(v done)" candidate

  echo '[{"name":"done"}]' > "$GH_DIR/protected.json"
  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" bq done protected-branch
}

test_scan_unreachable_remote() {
  local t=test_scan_unreachable_remote
  new_repo unreachable
  add_origin "$REPO"
  git -C "$REPO" branch stale
  own_branch "$REPO" moved
  git -C "$REPO" push -q origin moved:other
  gone_upstream "$REPO" stale
  gone_upstream "$REPO" moved
  scan "$REPO"
  eq "$t: control, pushed commits count while reachable" "$(r moved)" upstream-gone
  eq "$t: control, a gone upstream counts while reachable" "$(r stale)" upstream-gone

  git -C "$REPO" remote set-url origin "$TEST_ROOT/unreachable-missing.git"
  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  warned "$t" remote
  # origin/other is still there as a remote-tracking ref.
  kept "$t: nothing is judged pushed" bq moved unsaved-commits
  kept "$t: nothing is judged gone" bq stale no-evidence
}

test_scan_no_remote() {
  local t=test_scan_no_remote
  new_repo noremote
  merged_branch "$REPO" done
  own_branch "$REPO" wip

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  warned "$t" remote
  eq "$t: a merged branch is still a candidate" "$(v done)" candidate
  kept "$t: nothing is judged pushed" bq wip unsaved-commits
}

test_scan_gh_unauthenticated() {
  local t=test_scan_gh_unauthenticated dir="$TEST_ROOT/unauth-bin"
  new_repo unauth
  merged_branch "$REPO" done
  mkdir "$dir"
  printf '#!/bin/sh\necho "To get started with GitHub CLI, please run: gh auth login" >&2\nexit 4\n' > "$dir/gh"
  chmod +x "$dir/gh"

  PATH="$dir:$PATH" scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  warned "$t" gh
  eq "$t: the scan still judges" "$(v done)" candidate
}

# listing <count>: that many PRs, for the open or the closed listing.
listing() {
  jq -cn --argjson n "$1" \
    '[range($n) | {number: (. + 1), headRefName: "x-\(.)", headRefOid: ("0" * 40), state: "CLOSED"}]'
}

test_scan_gh_truncated_listing() {
  local t=test_scan_gh_truncated_listing full short
  new_repo truncated
  gh_fixtures truncated
  for full in open closed; do
    for short in open closed; do listing 999 > "$GH_DIR/$short.json"; done
    gh_scan "$REPO"
    unwarned "$t: one below the limit" gh

    listing 1000 > "$GH_DIR/$full.json"
    gh_scan "$REPO"
    eq "$t: $full at the limit, exit 0" "$RC" 0
    warned "$t: $full at the limit" gh
  done
}

test_scan_gh_runs_in_target_repo() {
  local t=test_scan_gh_runs_in_target_repo caller
  new_repo ghcwd-caller
  caller="$REPO"
  new_repo ghcwd-target
  gh_fixtures ghcwd

  PATH="$TEST_ROOT/ghbin:$PATH" run "$caller" --repo "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: the three calls ran in --repo's directory" \
    "$(LC_ALL=C sort "$GH_DIR/calls.log" 2> /dev/null)" \
    "$(printf '%s\n' "closed $REPO" "open $REPO" "protected $REPO")"
  eq "$t: no other gh call" "$(cat "$GH_DIR/unknown.log" 2> /dev/null)" ""
}

# The repo asks every fetch to prune, so only the scan's own flag prevents it.
test_scan_does_not_prune() {
  local t=test_scan_does_not_prune
  new_repo noprune
  add_origin "$REPO"
  git -C "$REPO" branch topic
  gone_upstream "$REPO" topic
  git -C "$REPO" config fetch.prune true
  git -C "$REPO" config remote.origin.prune true
  git -C "$REPO-origin.git" update-ref refs/heads/arrived refs/heads/main

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: the scan fetched" \
    "$(git -C "$REPO" rev-parse --verify --quiet refs/remotes/origin/arrived)" "$(sha_of "$REPO" main)"
  eq "$t: the deleted branch's tracking ref is still there" \
    "$(git -C "$REPO" rev-parse --verify --quiet refs/remotes/origin/topic)" "$(sha_of "$REPO" topic)"
}

# --- Conductor ----------------------------------------------------------------

test_scan_conductor_path_has_no_command() {
  local t=test_scan_conductor_path_has_no_command wt plain sha id
  new_repo condpath
  wt="$TEST_ROOT/condpath-home/conductor/workspaces/condpath/city"
  # Control: a folder that only looks like Conductor's.
  plain="$TEST_ROOT/condpath-home/conductor/workspaces-old/city"
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" plain "$plain"
  sha="$(sha_of "$REPO" done)"
  id="worktree:$wt@$(short12 "$sha")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: conductor" "$(wq "$wt" .conductor)" true
  eq "$t: no command" "$(wq "$wt" .command)" null
  eq "$t: verdict unchanged" "$(wv "$wt")" candidate
  eq "$t: reasons unchanged" "$(wr "$wt")" merged
  words "$t: tip_check unchanged" "$(wq "$wt" .tip_check)" git -C "$wt" rev-parse HEAD
  words "$t: status_check unchanged" "$(wq "$wt" .status_check)" \
    git -C "$wt" --no-optional-locks status --porcelain --untracked-files=all --ignore-submodules=none
  words "$t: restore unchanged" "$(wq "$wt" .restore)" git -C "$REPO" branch done "$sha"
  eq "$t: branch is not conductor" "$(bq done .conductor)" false
  words "$t: branch keeps its command" "$(bq done .command)" git -C "$REPO" branch -D done
  eq "$t: branch still requires the worktree" "$(bq done .requires)" "$id"
  eq "$t: control, not conductor" "$(wq "$plain" .conductor)" false
  words "$t: control, keeps its command" "$(wq "$plain" .command)" git -C "$REPO" worktree remove "$plain"
}

# unchanged_by_conductor: the fields a Conductor match must leave alone.
unchanged_by_conductor() {
  top '[.items[] | {id, verdict, reasons, requires, tip_check, status_check, restore}] | tojson'
}

test_scan_conductor_flag_has_no_command() {
  local t=test_scan_conductor_flag_has_no_command linked direct gone other before n wt
  new_repo condflag
  linked="$TEST_ROOT/condflag-linked"
  direct="$TEST_ROOT/condflag-direct"
  gone="$TEST_ROOT/condflag-gone"
  other="$TEST_ROOT/condflag-other"
  merged_worktree "$REPO" linked "$linked"
  merged_worktree "$REPO" direct "$direct"
  merged_worktree "$REPO" gone "$gone"
  merged_worktree "$REPO" other "$other"
  ln -s "$linked" "$TEST_ROOT/condflag-symlink"
  mv "$gone" "$gone-moved"
  scan "$REPO"
  before="$(unchanged_by_conductor)"
  eq "$t: control, not conductor without the flag" "$(wq "$linked" .conductor)" false
  words "$t: control, a command without the flag" "$(oq "$gone" .command)" git -C "$REPO" worktree remove "$gone"

  scan "$REPO" --conductor "$TEST_ROOT/condflag-symlink" --conductor "$direct" --conductor "$gone"

  eq "$t: exit 0" "$RC" 0
  for wt in "$linked" "$direct"; do
    eq "$t: ${wt##*/}, conductor" "$(wq "$wt" .conductor)" true
    eq "$t: ${wt##*/}, no command" "$(wq "$wt" .command)" null
    eq "$t: ${wt##*/}, still a candidate" "$(wv "$wt")" candidate
  done
  eq "$t: missing, conductor" "$(oq "$gone" .conductor)" true
  eq "$t: missing, no command" "$(oq "$gone" .command)" null
  eq "$t: missing, still a candidate" "$(oq "$gone" .verdict)" candidate
  eq "$t: verdicts, reasons, checks and restore are unchanged" "$(unchanged_by_conductor)" "$before"
  eq "$t: a worktree not named is not conductor" "$(wq "$other" .conductor)" false
  words "$t: a worktree not named keeps its command" "$(wq "$other" .command)" \
    git -C "$REPO" worktree remove "$other"
  for n in linked direct gone; do
    eq "$t: branch $n is not conductor" "$(bq "$n" .conductor)" false
    words "$t: branch $n keeps its command" "$(bq "$n" .command)" git -C "$REPO" branch -D "$n"
  done

  scan "$REPO" --conductor
  check_error "$t: --conductor without a value" 2
}

test_scan_moved_tip_changes_id() {
  local t=test_scan_moved_tip_changes_id wt old new branch_id wt_id
  new_repo movedtip
  wt="$TEST_ROOT/movedtip-wt"
  merged_worktree "$REPO" done "$wt"
  old="$(sha_of "$REPO" done)"
  scan "$REPO"
  branch_id="$(bq done .id)"
  wt_id="$(wq "$wt" .id)"
  eq "$t: branch id before" "$branch_id" "branch:done@$(short12 "$old")"
  eq "$t: worktree id before" "$wt_id" "worktree:$wt@$(short12 "$old")"
  commit_on "$wt" "after the report"
  new="$(sha_of "$REPO" done)"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: branch id after" "$(bq done .id)" "branch:done@$(short12 "$new")"
  eq "$t: worktree id after" "$(wq "$wt" .id)" "worktree:$wt@$(short12 "$new")"
  holds "$t: neither old id is listed" "all(.items[]; .id != \"$branch_id\" and .id != \"$wt_id\")"
}

test_scan_tip_and_status_checks_run() {
  local t=test_scan_tip_and_status_checks_run wt det gone i n=0 kind path sha label rc listed
  new_repo "checks re po's"
  wt="$TEST_ROOT/checks wt's"
  det="$TEST_ROOT/checks-det"
  gone="$TEST_ROOT/checks gone's"
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" gone "$gone"
  merged_branch "$REPO" 'odd$(id);name'
  git -C "$REPO" worktree add -q --detach "$det" done
  mv "$gone" "$TEST_ROOT/checks-moved"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  # Main checkout, two worktrees, one orphan, four branches.
  holds "$t: every kind is listed" \
    '[.items[].kind] | sort == ["branch","branch","branch","branch","orphan","worktree","worktree","worktree"]'
  n="$(top '.items | length')"
  i=0
  while [ "$i" -lt "${n:-0}" ]; do
    kind="$(top ".items[$i].kind")"
    path="$(top ".items[$i].path")"
    sha="$(top ".items[$i].sha")"
    label="$t: $kind $(top ".items[$i].name")"

    run_check "$(top ".items[$i].tip_check")"
    rc=$?
    eq "$label, tip_check exits 0" "$rc" 0
    if [ "$kind" = orphan ]; then
      listed="$(printf '%s\n' "$CHECK_OUT" \
        | P="worktree $path" awk '$0 == ENVIRON["P"] { f = 1; next } f && /^HEAD / { print $2; exit }')"
      eq "$label, tip_check lists it at its sha" "$listed" "$sha"
    else
      eq "$label, tip_check prints its sha" "$CHECK_OUT" "$sha"
    fi

    if [ "$kind" = worktree ]; then
      run_check "$(top ".items[$i].status_check")"
      rc=$?
      eq "$label, status_check exits 0" "$rc" 0
      eq "$label, status_check reports a clean tree" "$CHECK_OUT" ""
      eq "$label, status_check writes no warning" "$CHECK_ERR" ""
    else
      eq "$label, no status_check" "$(top ".items[$i].status_check")" null
    fi
    i=$((i + 1))
  done
}

# --- errors -------------------------------------------------------------------

test_scan_bad_days_exits_2() {
  local t=test_scan_bad_days_exits_2 bad
  new_repo baddays

  # The last two overflow shell arithmetic: one wraps negative, one (2^64) to 0.
  # Either would later make everything read as idle.
  for bad in abc -1 1.5 "" 9999999999999999999 18446744073709551616; do
    scan "$REPO" --days "$bad"
    check_error "$t: --days '$bad'" 2
  done
  scan "$REPO" --days
  check_error "$t: --days without a value" 2
}

test_scan_bad_flag_exits_2() {
  local t=test_scan_bad_flag_exits_2
  new_repo badflag

  scan "$REPO" --bogus
  check_error "$t: unknown flag" 2
  run "$REPO" --repo
  check_error "$t: --repo without a value" 2
}

test_scan_old_git_exits_2() {
  local t=test_scan_old_git_exits_2 dir="$TEST_ROOT/oldgit-bin"
  new_repo oldgit
  mkdir "$dir"
  printf '#!/bin/sh\ncase "$1" in --version | version) echo "git version 2.37.9"; exit 0 ;; esac\nexec "%s" "$@"\n' \
    "$REAL_GIT" > "$dir/git"
  chmod +x "$dir/git"

  PATH="$dir:$PATH" scan "$REPO"

  check_error "$t" 2
}

test_scan_missing_jq_exits_2() {
  local t=test_scan_missing_jq_exits_2 dir="$TEST_ROOT/nojq-bin" tool src
  new_repo nojq
  mkdir "$dir"
  for tool in bash sh env git dirname basename sed awk grep sort head tail cut tr cat wc \
    date mktemp rm cp mv mkdir ln ls find cmp stat readlink uname expr xargs; do
    if src="$(command -v "$tool")"; then ln -s "$src" "$dir/$tool"; fi
  done

  PATH="$dir" scan "$REPO"

  check_error "$t" 2
}

test_scan_not_a_repo_exits_1() {
  local t=test_scan_not_a_repo_exits_1 dir="$TEST_ROOT/notrepo"
  mkdir "$dir"

  run "$dir"
  check_error "$t: from the current directory" 1

  new_repo notrepo-caller
  run "$REPO" --repo "$dir"
  check_error "$t: named by --repo" 1
}

test_scan_no_base_exits_1() {
  local t=test_scan_no_base_exits_1
  new_repo nobase work

  scan "$REPO"

  check_error "$t" 1
  if grep -q -E 'base_branch|origin/HEAD' "$TEST_ROOT/run.err"; then
    pass "$t: the message names what to set"
  else
    fail "$t: the message names what to set (stderr: $ERR)"
  fi
}

test_scan_broken_manifest_exits_1() {
  local t=test_scan_broken_manifest_exits_1
  new_repo badmanifest
  manifest "$REPO" 'base_branch:
  name: main'

  scan "$REPO"

  check_error "$t" 1
}

# Without the worktree list a checked-out branch would look free to delete.
test_scan_failed_worktree_list_exits_1() {
  local t=test_scan_failed_worktree_list_exits_1 dir="$TEST_ROOT/nolist-bin"
  new_repo nolist
  merged_worktree "$REPO" done "$TEST_ROOT/nolist-wt"
  failing_git "$dir" "worktree list"

  PATH="$dir:$PATH" scan "$REPO"

  check_error "$t" 1
}

# base-branch fails here and local main recovers, so its message must not turn up
# beside a later, unrelated failure.
test_scan_recovered_base_failure_stays_silent_on_exit_1() {
  local t=test_scan_recovered_base_failure_stays_silent_on_exit_1 dir="$TEST_ROOT/recovered-bin" why
  local message="pass a base explicitly"
  new_repo recovered
  failing_git "$dir" "worktree list"
  why="$(cd "$REPO" && "$REPO_ROOT/shared/base-branch" 2>&1)"
  case "$why" in
    *"$message"*) pass "$t: fixture, base-branch fails with that message" ;;
    *) fail "$t: fixture, base-branch fails with that message (got: '$why')" ;;
  esac
  scan "$REPO"
  eq "$t: control, the fallback finds the base" "$(top .base)" main

  PATH="$dir:$PATH" scan "$REPO"

  check_error "$t" 1
  if grep -q "$message" "$TEST_ROOT/run.err"; then
    fail "$t: base-branch's message is not printed (stderr: $ERR)"
  else
    pass "$t: base-branch's message is not printed"
  fi
}

# Falling back to local main here would judge against the wrong history.
test_scan_failed_origin_base_check_exits_1() {
  local t=test_scan_failed_origin_base_check_exits_1 dir="$TEST_ROOT/noverify-bin"
  new_repo noverify
  add_origin "$REPO"
  git -C "$REPO" remote set-head origin main > /dev/null
  merged_branch "$REPO" merged-locally-only
  mkdir "$dir"
  # Fails only a ref check that names origin/main, however it spells the ref.
  printf '#!/bin/sh\ncase " $* " in *" rev-parse "* | *" show-ref "*)\n  case " $* " in *origin/main*) echo "stub failure" >&2; exit 128 ;; esac ;;\nesac\nexec "%s" "$@"\n' \
    "$REAL_GIT" > "$dir/git"
  chmod +x "$dir/git"
  scan "$REPO"
  eq "$t: control, kept against origin/main" "$(v merged-locally-only)" keep

  PATH="$dir:$PATH" scan "$REPO"

  check_error "$t" 1
}

# The manifest names the base, so base-branch never reads origin/HEAD and the
# only read left to fail is the scan's own, for the protected branches.
test_scan_failed_origin_head_read_exits_1() {
  local t=test_scan_failed_origin_head_read_exits_1 dir="$TEST_ROOT/nosymref-bin"
  new_repo nosymref
  manifest "$REPO" 'base_branch: main'
  failing_git "$dir" symbolic-ref
  scan "$REPO"
  eq "$t: control, scans with a working git" "$RC" 0

  PATH="$dir:$PATH" scan "$REPO"

  check_error "$t" 1
}

# seal_ref <test> <repo> <full-ref>: make the loose ref file unreadable. Sets
# SEALED. Returns 1, with a message, when the file stays readable.
seal_ref() {
  SEALED="$2/.git/$3"
  eq "$1: fixture, $3 is a loose ref" "$([ -f "$SEALED" ] && echo loose)" loose
  chmod 000 "$SEALED"
  if cat "$SEALED" > /dev/null 2>&1; then
    chmod 644 "$SEALED"
    echo "  [SKIP] $1: a mode 000 ref file is still readable (running as root?)"
    return 1
  fi
  # Real git answers 1, as for a ref that is not there. A stub cannot show this.
  eq "$1: fixture, git reports the unreadable ref as absent" \
    "$(git -C "$2" rev-parse --verify --quiet "$3" > /dev/null 2>&1; echo "rc=$?")" "rc=1"
}

# unreadable_origin_base <test> <repo-name> <origin-head: set|unset>: a branch
# merged only into local main must never be judged there while origin/main exists.
unreadable_origin_base() {
  local t="$1" head=""
  new_repo "$2"
  manifest "$REPO" 'base_branch: main'
  add_origin "$REPO"
  if [ "$3" = set ]; then
    git -C "$REPO" remote set-head origin main > /dev/null
    head=refs/remotes/origin/main
  else
    # Or the control scan's fetch creates origin/HEAD (git 2.48 and later).
    git -C "$REPO" config remote.origin.followRemoteHEAD never
  fi
  merged_branch "$REPO" merged-locally-only
  eq "$t: fixture, origin/HEAD" "$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD)" "$head"
  eq "$t: fixture, the branch is merged into local main" \
    "$(git -C "$REPO" merge-base --is-ancestor merged-locally-only main; echo "rc=$?")" "rc=0"

  scan "$REPO"
  eq "$t: control, exit 0 with a readable ref" "$RC" 0
  eq "$t: control, the branch is kept" "$(v merged-locally-only)" keep

  seal_ref "$t" "$REPO" refs/remotes/origin/main || return 0
  scan "$REPO"
  chmod 644 "$SEALED"

  check_error "$t" 1
}

test_scan_unreadable_origin_base_exits_1() {
  unreadable_origin_base test_scan_unreadable_origin_base_exits_1 sealedorigin unset
}

test_scan_unreadable_origin_base_with_origin_head_exits_1() {
  unreadable_origin_base test_scan_unreadable_origin_base_with_origin_head_exits_1 sealedhead set
}

test_scan_unreadable_local_base_exits_1() {
  local t=test_scan_unreadable_local_base_exits_1
  new_repo sealedlocal
  git -C "$REPO" branch master
  # HEAD must not be the sealed ref, or the scan could fail for that instead.
  git -C "$REPO" switch -q -c work
  eq "$t: fixture, there is no origin" "$(git -C "$REPO" remote)" ""

  scan "$REPO"
  eq "$t: control, main is the base while readable" "$(top .base)" main

  seal_ref "$t" "$REPO" refs/heads/main || return 0
  scan "$REPO"
  chmod 644 "$SEALED"

  check_error "$t" 1
}

# --- facts and report text ----------------------------------------------------

test_scan_status_check_text_is_unchanged() {
  local t=test_scan_status_check_text_is_unchanged wt quoted flags
  new_repo statustext
  wt="$TEST_ROOT/statustext-wt"
  quoted="$TEST_ROOT/statustext wt's"
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" quoted "$quoted"
  flags="--no-optional-locks status --porcelain --untracked-files=all --ignore-submodules=none"

  capture_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: plain path, byte for byte" "$(wq "$wt" .status_check)" "git -C '$wt' $flags"
  eq "$t: quoted path, byte for byte" "$(wq "$quoted" .status_check)" \
    "git -C '$TEST_ROOT/statustext wt'\\''s' $flags"
  eq "$t: the facts carry status_args" "$(jq -r 'has("status_args")' "$FACTS")" true
}

test_scan_facts_counts_start_as_zero_and_false() {
  local t=test_scan_facts_counts_start_as_zero_and_false wt="$TEST_ROOT/factzero-wt"
  new_repo factzero
  merged_worktree "$REPO" done "$wt"

  capture_scan "$REPO"

  eq "$t: a worktree with a branch" \
    "$(fact "$wt" '[.unsaved, .on_comparison, .first_parent] | tojson')" '[0,false,false]'
}

# Over 1 MB of stash list: more than one command line can carry on macOS or Linux.
test_scan_many_long_stashes_still_reports() {
  local t=test_scan_many_long_stashes_still_reports long i sha
  new_repo manystash
  merged_branch "$REPO" done
  merged_branch "$REPO" held
  long="$(printf '%060000d' 0)"
  echo change >> "$REPO/file"
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    sha="$(git -C "$REPO" stash create "s$i")"
    git -C "$REPO" stash store -m "On held: $i $long" "$sha"
  done
  echo base > "$REPO/file"
  eq "$t: fixture, the list is over 1 MB" \
    "$([ "$(git -C "$REPO" stash list --format='%P%x1f%gs' | wc -c)" -gt 1048576 ] && echo long)" long

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: the stashed branch" bq held stash
  eq "$t: another is a candidate" "$(v done)" candidate
}

# --- directories that may be on an unmounted disk -----------------------------

# repoint_worktree <repo> <admin-name> <path>: the worktree entry now names a path,
# which is never created: only the fixture's admin file changes.
repoint_worktree() { printf '%s/.git\n' "$3" > "$1/.git/worktrees/$2/gitdir"; }

test_scan_missing_worktree_under_mount_root_is_check_failed() {
  local t=test_scan_missing_worktree_under_mount_root_is_check_failed root wt n=0 sub
  local roots="/Volumes /mnt /media /run/media"
  # Any folder already in /media or /run/media stands for <x>.
  for sub in /media/* /run/media/*; do
    [ ! -d "$sub" ] || roots="$roots $sub"
  done
  new_repo mountroot

  for root in $roots; do
    n=$((n + 1))
    if ! { [ -d "$root" ] && [ -r "$root" ] && [ -x "$root" ]; }; then
      echo "  [SKIP] $t: no readable $root on this machine"
      continue
    fi
    merged_worktree "$REPO" "done-$n" "$TEST_ROOT/mount-$n"
    wt="$root/stale-scan-test-absent.$$/wt-$n"
    repoint_worktree "$REPO" "mount-$n" "$wt"

    scan "$REPO"

    eq "$t: $root, exit 0" "$RC" 0
    kept "$t: $root" wq "$wt" check-failed
    noted "$t: $root" "$wt" "check failed: directory"
    eq "$t: $root, not an orphan" "$(oq "$wt" .id)" ""
    eq "$t: $root, branch kept" "$(v "done-$n")" keep
    eq "$t: $root, branch has no command" "$(bq "done-$n" .command)" null
  done
}

test_scan_missing_worktree_under_lookalike_root_is_orphan() {
  local t=test_scan_missing_worktree_under_lookalike_root_is_orphan wt
  new_repo lookalike
  mkdir "$TEST_ROOT/Volumes" "$TEST_ROOT/media"
  merged_worktree "$REPO" done "$TEST_ROOT/Volumes/wt"
  merged_worktree "$REPO" other "$TEST_ROOT/media/wt-other"
  mv "$TEST_ROOT/Volumes/wt" "$TEST_ROOT/lookalike-moved"
  mv "$TEST_ROOT/media/wt-other" "$TEST_ROOT/lookalike-moved-other"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  for wt in "$TEST_ROOT/Volumes/wt" "$TEST_ROOT/media/wt-other"; do
    eq "$t: ${wt##*/}, orphan candidate" "$(oq "$wt" .verdict)" candidate
  done
}

# --- what gh and lsof could not answer ----------------------------------------

# all_branches_kept <label> <check>: every branch item, and every worktree with a
# branch, is kept for that failed check.
all_branches_kept() {
  holds "$1: every branch is kept" \
    "[.items[] | select(.kind == \"branch\")] | length > 0 and all(.[]; .verdict == \"keep\"
      and .command == null and (.reasons | index(\"check-failed\") != null)
      and (.notes | index(\"check failed: $2\") != null))"
}

test_scan_github_origin_failed_listing_keeps_branches() {
  local t=test_scan_github_origin_failed_listing_keeps_branches url wt det listing check what
  local urls="https://github.com/acme/widget https://github.com/acme/widget.git
    git@github.com:acme/widget git@github.com:acme/widget.git
    ssh://git@github.com/acme/widget ssh://git@github.com/acme/widget.git"
  new_repo ghfail
  wt="$TEST_ROOT/ghfail-wt"
  det="$TEST_ROOT/ghfail-det"
  merged_worktree "$REPO" done "$wt"
  merged_branch "$REPO" loose
  git -C "$REPO" worktree add -q --detach "$det" loose
  # shellcheck disable=SC2086
  github_origin "$REPO" $urls
  gh_fixtures ghfail

  for url in $urls; do
    git -C "$REPO" config remote.origin.url "$url"
    eq "$t: fixture, git config names $url" "$(git -C "$REPO" config remote.origin.url)" "$url"
    for listing in open protected; do
      if [ "$listing" = open ]; then
        check="open-prs" what="open PRs"
      else
        check="protected-branches" what="protected branches"
      fi
      gh_scan "$REPO"
      eq "$t: $url, control, candidate" "$(v loose)" candidate
      echo "gh: boom" > "$GH_DIR/$listing.fail"

      gh_scan "$REPO"
      rm "$GH_DIR/$listing.fail"

      eq "$t: $url $listing, exit 0" "$RC" 0
      all_branches_kept "$t: $url $listing" "$check"
      kept "$t: $url $listing, worktree with a branch" wq "$wt" check-failed
      noted "$t: $url $listing" "$wt" "check failed: $check"
      eq "$t: $url $listing, detached worktree is judged as before" "$(wv "$det")" candidate
      has_warning "$t: $url $listing, warning" "gh: cannot list $what; they were not checked: gh: boom"
    done
  done
}

# The URL is put together here. Why: written out, a user before the host reads as
# an email address to the repo's leak check.
test_scan_github_origin_with_user_failed_listing_keeps_branches() {
  local t=test_scan_github_origin_with_user_failed_listing_keeps_branches user=someone
  new_repo ghuser
  merged_branch "$REPO" done
  github_origin "$REPO" "https://${user}@github.com/acme/widget.git"
  gh_fixtures ghuser
  gh_scan "$REPO"
  eq "$t: control, candidate" "$(v done)" candidate
  echo "gh: boom" > "$GH_DIR/open.fail"

  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  all_branches_kept "$t" open-prs
}

test_scan_github_origin_failed_closed_listing_only_warns() {
  local t=test_scan_github_origin_failed_closed_listing_only_warns
  new_repo ghclosedfail
  merged_branch "$REPO" done
  github_origin "$REPO" https://github.com/acme/widget.git
  gh_fixtures ghclosedfail
  printf 'gh: closed boom\nsecond line\n' > "$GH_DIR/closed.fail"

  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: still a candidate" "$(v done)" candidate
  has_warning "$t: warning has the first stderr line" \
    "gh: cannot list closed PRs; they were not checked: gh: closed boom"
}

test_scan_non_github_origin_failed_listing_only_warns() {
  local t=test_scan_non_github_origin_failed_listing_only_warns url n=0
  for url in https://gitlab.example/acme/widget.git git@github.example.com:acme/widget.git \
    https://github.com.example/acme/widget.git https://notgithub.com/acme/widget; do
    n=$((n + 1))
    new_repo "nongithub-$n"
    merged_branch "$REPO" done
    github_origin "$REPO" "$url"

    # The default gh stub fails every call.
    scan "$REPO"

    eq "$t: $url, exit 0" "$RC" 0
    eq "$t: $url, still a candidate" "$(v done)" candidate
    has_warning "$t: $url, no stderr, no suffix" "gh: cannot list open PRs; they were not checked"
  done
}

test_scan_github_origin_without_gh_only_warns() {
  local t=test_scan_github_origin_without_gh_only_warns farm="$TEST_ROOT/nogh-bin"
  new_repo nogh
  merged_branch "$REPO" done
  github_origin "$REPO" https://github.com/acme/widget.git
  path_without "$farm" gh
  eq "$t: fixture, gh is not installed" "$(PATH="$farm" command -v gh)" ""

  PATH="$farm" scan "$REPO"
  rm -rf "$farm"

  eq "$t: exit 0" "$RC" 0
  eq "$t: still a candidate" "$(v done)" candidate
  warned "$t" gh
}

test_scan_silent_lsof_keeps_linked_worktrees() {
  local t=test_scan_silent_lsof_keeps_linked_worktrees wt det gone dir="$TEST_ROOT/silentlsof-bin"
  new_repo silentlsof
  wt="$TEST_ROOT/silentlsof-wt"
  det="$TEST_ROOT/silentlsof-det"
  gone="$TEST_ROOT/silentlsof-gone"
  merged_worktree "$REPO" done "$wt"
  merged_worktree "$REPO" gone "$gone"
  merged_branch "$REPO" loose
  git -C "$REPO" worktree add -q --detach "$det" loose
  mv "$gone" "$gone-moved"
  mkdir "$dir"
  printf '#!/bin/sh\nexit 1\n' > "$dir/lsof"
  chmod +x "$dir/lsof"

  PATH="$dir:$PATH" scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  warned "$t" lsof
  kept "$t: with a branch" wq "$wt" check-failed
  noted "$t: with a branch" "$wt" "check failed: processes"
  kept "$t: detached" wq "$det" check-failed
  noted "$t: detached" "$det" "check failed: processes"
  eq "$t: its branch is kept" "$(v done)" keep
  eq "$t: a missing worktree is not affected" "$(oq "$gone" .verdict)" candidate
  eq "$t: a branch with no worktree is not affected" "$(v loose)" candidate
  eq "$t: the main checkout is not a linked worktree" \
    "$(wq "$REPO" '.notes | index("check failed: processes")')" null
}

test_scan_missing_lsof_only_warns() {
  local t=test_scan_missing_lsof_only_warns farm="$TEST_ROOT/nolsof-bin" wt="$TEST_ROOT/nolsof-wt"
  new_repo nolsof
  merged_worktree "$REPO" done "$wt"
  path_without "$farm" lsof
  eq "$t: fixture, lsof is not installed" "$(PATH="$farm" command -v lsof)" ""

  PATH="$farm" scan "$REPO"
  rm -rf "$farm"

  eq "$t: exit 0" "$RC" 0
  warned "$t" lsof
  eq "$t: still a candidate" "$(wv "$wt")" candidate
  eq "$t: reasons" "$(wr "$wt")" merged
}

# --- forks: gh answers for upstream -------------------------------------------

test_scan_fork_listings_are_unioned_with_origin() {
  local t=test_scan_fork_listings_are_unioned_with_origin url how n i=0
  # A trailing slash must not end up in GH_REPO.
  for url in https://github.com/acme/widget https://github.com/acme/widget.git \
    https://github.com/acme/widget/ https://github.com/acme/widget.git/ \
    git@github.com:acme/widget git@github.com:acme/widget.git \
    ssh://git@github.com/acme/widget ssh://git@github.com/acme/widget.git; do
    for how in second-remote gh-resolved; do
      i=$((i + 1))
      new_repo "fork-$i"
      for n in open-default open-origin prot-default prot-origin plain; do merged_branch "$REPO" "$n"; done
      github_origin "$REPO" "$url"
      if [ "$how" = second-remote ]; then
        git -C "$REPO" remote add upstream "$TEST_ROOT/fork-$i-upstream.git"
      else
        git -C "$REPO" config remote.origin.gh-resolved base
      fi
      gh_fixtures "fork-$i"
      echo '[{"headRefName":"open-default"}]' > "$GH_DIR/open.json"
      echo '[{"headRefName":"open-origin"}]' > "$GH_DIR/open-pinned.json"
      echo '[{"name":"prot-default"}]' > "$GH_DIR/protected.json"
      echo '[{"name":"prot-origin"}]' > "$GH_DIR/protected-pinned.json"

      gh_scan "$REPO"

      eq "$t: $url $how, exit 0" "$RC" 0
      eq "$t: $url $how, the calls" "$(LC_ALL=C sort "$GH_DIR/calls.log" 2> /dev/null)" \
        "$(printf '%s\n' "closed $REPO" "open $REPO" "open $REPO GH_REPO=acme/widget" \
          "protected $REPO" "protected $REPO GH_REPO=acme/widget")"
      for n in default origin; do
        kept "$t: $url $how, open PR ($n)" bq "open-$n" open-pr
        kept "$t: $url $how, protected ($n)" bq "prot-$n" protected-branch
      done
      eq "$t: $url $how, another branch is a candidate" "$(v plain)" candidate
    done
  done
}

test_scan_single_remote_lists_once() {
  local t=test_scan_single_remote_lists_once
  new_repo oneremote
  github_origin "$REPO" https://github.com/acme/widget.git
  gh_fixtures oneremote

  GH_REPO=evil/elsewhere gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: one listing each, GH_REPO unset" "$(LC_ALL=C sort "$GH_DIR/calls.log" 2> /dev/null)" \
    "$(printf '%s\n' "closed $REPO" "open $REPO" "protected $REPO")"
}

test_scan_non_github_origin_with_two_remotes_lists_once() {
  local t=test_scan_non_github_origin_with_two_remotes_lists_once
  new_repo tworemotes
  add_origin "$REPO"
  git -C "$REPO" remote add upstream https://github.com/acme/widget.git
  gh_fixtures tworemotes

  gh_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: one listing each" "$(LC_ALL=C sort "$GH_DIR/calls.log" 2> /dev/null)" \
    "$(printf '%s\n' "closed $REPO" "open $REPO" "protected $REPO")"
}

test_scan_fork_failed_origin_listing_keeps_branches() {
  local t=test_scan_fork_failed_origin_listing_keeps_branches listing check
  new_repo forkfail
  merged_branch "$REPO" done
  github_origin "$REPO" https://github.com/acme/widget.git
  git -C "$REPO" remote add upstream "$TEST_ROOT/forkfail-upstream.git"
  gh_fixtures forkfail
  gh_scan "$REPO"
  eq "$t: control, candidate" "$(v done)" candidate

  for listing in open protected; do
    if [ "$listing" = open ]; then check="open-prs"; else check="protected-branches"; fi
    echo "gh: pinned boom" > "$GH_DIR/$listing-pinned.fail"

    gh_scan "$REPO"
    rm "$GH_DIR/$listing-pinned.fail"

    eq "$t: $listing, exit 0" "$RC" 0
    all_branches_kept "$t: $listing" "$check"
  done
}

# --- stderr in warnings -------------------------------------------------------

# A mktemp that logs what it makes. Why: macOS mktemp ignores TMPDIR without a
# template, so an empty TMPDIR alone would not show a file left behind.
mkdir "$TEST_ROOT/mktempbin"
printf '#!/bin/sh\nf="$("%s" "$@")" || exit\necho "$f" >> "%s"\necho "$f"\n' \
  "$(command -v mktemp)" "$TEST_ROOT/mktemp.made" > "$TEST_ROOT/mktempbin/mktemp"
chmod +x "$TEST_ROOT/mktempbin/mktemp"

# tmp_scan <repo> [args...]: a scan whose temp files can be looked for afterwards.
tmp_scan() {
  rm -rf "$TEST_ROOT/scan-tmp"
  mkdir "$TEST_ROOT/scan-tmp"
  : > "$TEST_ROOT/mktemp.made"
  TMPDIR="$TEST_ROOT/scan-tmp" PATH="$TEST_ROOT/mktempbin:$PATH" scan "$@"
}

# no_temp_left <label>: after tmp_scan. xcrun_db is the macOS git shim's cache.
no_temp_left() {
  local f left
  left="$(find "$TEST_ROOT/scan-tmp" -mindepth 1 ! -name 'xcrun_db*'
    while IFS= read -r f; do [ ! -e "$f" ] || echo "$f"; done < "$TEST_ROOT/mktemp.made")"
  eq "$1: no temp file left" "$left" ""
}

test_scan_failed_ls_remote_warns_with_stderr() {
  local t=test_scan_failed_ls_remote_warns_with_stderr dir="$TEST_ROOT/nolsremote-bin"
  new_repo nolsremote
  add_origin "$REPO"
  failing_git "$dir" ls-remote

  PATH="$dir:$PATH" tmp_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  has_warning "$t: first stderr line only" \
    "remote: cannot reach origin; no commit counts as pushed: stub failure"
  no_temp_left "$t"
}

test_scan_failed_fetch_warns_with_stderr() {
  local t=test_scan_failed_fetch_warns_with_stderr dir="$TEST_ROOT/nofetch-bin"
  new_repo nofetch
  add_origin "$REPO"
  failing_git "$dir" fetch

  PATH="$dir:$PATH" tmp_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  has_warning "$t: first stderr line only" \
    "remote: fetch failed; remote-tracking refs may be out of date: stub failure"
  no_temp_left "$t"
}

test_scan_failed_pr_head_fetch_warns_with_stderr() {
  local t=test_scan_failed_pr_head_fetch_warns_with_stderr dir="$TEST_ROOT/noprhead-bin"
  new_repo noprhead
  add_origin "$REPO"
  own_branch "$REPO" behind
  gh_fixtures noprhead
  echo "[$(pr_json 7 behind 1111111111111111111111111111111111111111 MERGED)]" > "$GH_DIR/closed.json"
  failing_git "$dir" refs/pull/7/head

  PATH="$dir:$TEST_ROOT/ghbin:$PATH" tmp_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  has_warning "$t: first stderr line only" \
    "remote: cannot fetch PR heads; some branches may be kept: stub failure"
  no_temp_left "$t"
}

test_scan_failed_gh_listing_warns_with_stderr() {
  local t=test_scan_failed_gh_listing_warns_with_stderr f
  new_repo ghstderr
  gh_fixtures ghstderr
  for f in open closed protected; do printf 'boom %s\nsecond line\n' "$f" > "$GH_DIR/$f.fail"; done

  PATH="$TEST_ROOT/ghbin:$PATH" tmp_scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  has_warning "$t: open PRs" "gh: cannot list open PRs; they were not checked: boom open"
  has_warning "$t: closed PRs" "gh: cannot list closed PRs; they were not checked: boom closed"
  has_warning "$t: protected" "gh: cannot list protected branches; they were not checked: boom protected"
  no_temp_left "$t"
}

# --- a base that origin could not refresh -------------------------------------

test_scan_stale_origin_compares_with_local_base() {
  local t=test_scan_stale_origin_compares_with_local_base cmd dir
  new_repo staleorigin
  manifest "$REPO" 'base_branch: main'
  merged_branch "$REPO" on-origin-only
  add_origin "$REPO"
  git -C "$REPO" reset -q --hard HEAD~1
  merged_branch "$REPO" on-local
  scan "$REPO"
  eq "$t: control, origin/main while it refreshes" "$(r on-origin-only)" merged

  for cmd in ls-remote fetch; do
    dir="$TEST_ROOT/staleorigin-$cmd-bin"
    failing_git "$dir" "$cmd"

    PATH="$dir:$PATH" scan "$REPO"

    eq "$t: $cmd failed, exit 0" "$RC" 0
    eq "$t: $cmd failed, base" "$(top .base)" main
    eq "$t: $cmd failed, merged into local main" "$(r on-local)" merged
    eq "$t: $cmd failed, merged only into stale origin/main is kept" "$(v on-origin-only)" keep
    eq "$t: $cmd failed, and not called merged" "$(bq on-origin-only '.reasons | index("merged")')" null
    has_warning "$t: $cmd failed, warning" \
      "remote: compared with the local main, as origin's could not be refreshed"
  done
}

test_scan_stale_origin_without_local_base_warns() {
  local t=test_scan_stale_origin_without_local_base_warns cmd dir
  new_repo nolocalbase
  manifest "$REPO" 'base_branch: main'
  merged_branch "$REPO" done
  add_origin "$REPO"
  git -C "$REPO" branch -m main work
  eq "$t: fixture, no local main" "$(git -C "$REPO" for-each-ref refs/heads/main)" ""

  for cmd in ls-remote fetch; do
    dir="$TEST_ROOT/nolocalbase-$cmd-bin"
    failing_git "$dir" "$cmd"

    PATH="$dir:$PATH" scan "$REPO"

    eq "$t: $cmd failed, exit 0" "$RC" 0
    eq "$t: $cmd failed, compared with origin/main" "$(r done)" merged
    has_warning "$t: $cmd failed, warning" \
      "remote: origin/main is the last fetched copy and may be out of date"
  done
}

test_scan_failed_live_heads_filter_warns() {
  local t=test_scan_failed_live_heads_filter_warns dir="$TEST_ROOT/nobatch-bin"
  new_repo nobatch
  own_branch "$REPO" pushed
  add_origin "$REPO"
  failing_git "$dir" "cat-file --batch-check=%(objectname) %(objecttype)"
  scan "$REPO" --days 1
  eq "$t: control, pushed commits count" "$(r pushed)" idle

  PATH="$dir:$PATH" scan "$REPO" --days 1

  eq "$t: exit 0" "$RC" 0
  has_warning "$t: warning" \
    "remote: cannot read which heads of origin are held locally; pushed commits were not counted"
  kept "$t: nothing is counted as pushed" bq pushed unsaved-commits
}

# --- gaps the review found ----------------------------------------------------

test_scan_squash_not_matched_merge_default_driver() {
  local t=test_scan_squash_not_matched_merge_default_driver
  new_repo mergedefault
  git -C "$REPO" branch topic
  commit_file "$REPO" topic file theirs
  commit_file "$REPO" main file ours
  git -C "$REPO" config merge.default ours
  git -C "$REPO" config merge.ours.driver true
  add_origin "$REPO"
  eq "$t: fixture, the merge drops the change and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no evidence" "$(r topic)" no-evidence
}

# The branch turns every line ending to CRLF, which a renormalizing merge undoes.
test_scan_squash_not_matched_merge_renormalize() {
  local t=test_scan_squash_not_matched_merge_renormalize
  new_repo renormalize
  commit_file "$REPO" main file 'a\nb\nc\nd\ne'
  git -C "$REPO" branch topic
  commit_file "$REPO" topic file 'a\r\nb\r\nc\r\nd\r\ne\r'
  commit_file "$REPO" main file 'a\nb\nc\nd\nlast'
  add_origin "$REPO"
  git -C "$REPO" config core.autocrlf true
  git -C "$REPO" config merge.renormalize true
  eq "$t: fixture, the merge drops the change and exits 0" \
    "$(git -C "$REPO" merge-tree --write-tree main topic; echo "rc=$?")" \
    "$(printf '%s\nrc=0' "$(sha_of "$REPO" 'main^{tree}')")"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: kept" "$(v topic)" keep
  eq "$t: no evidence" "$(r topic)" no-evidence
}

test_scan_failed_second_count_is_kept() {
  local t=test_scan_failed_second_count_is_kept dir="$TEST_ROOT/nostdin-bin"
  new_repo nostdin
  add_origin "$REPO"
  own_branch "$REPO" unpushed
  failing_git "$dir" "rev-list --count --stdin"
  scan "$REPO" --days 1
  kept "$t: control" bq unpushed unsaved-commits

  PATH="$dir:$PATH" scan "$REPO" --days 1

  eq "$t: exit 0" "$RC" 0
  kept "$t" bq unpushed check-failed
}

# A fetch without an empty --refmap applies this refspec and rewinds the branch.
test_scan_fetch_leaves_local_branches() {
  local t=test_scan_fetch_leaves_local_branches before copy="$TEST_ROOT/mirrorspec-copy"
  new_repo mirrorspec
  own_branch "$REPO" ahead
  add_origin "$REPO"
  git -C "$REPO" switch -q ahead
  commit_on "$REPO" "only local"
  git -C "$REPO" switch -q --detach main
  git -C "$REPO" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
  before="$(sha_of "$REPO" ahead)"
  cp -R "$REPO" "$copy"
  git -C "$copy" fetch -q origin '+refs/heads/*:refs/remotes/origin/*'
  eq "$t: fixture, a plain fetch moves the branch" \
    "$([ "$(sha_of "$copy" ahead)" != "$before" ] && echo moved)" moved

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: the branch has its commit" "$(sha_of "$REPO" ahead)" "$before"
}

test_scan_upstream_with_other_name_takes_its_prs() {
  local t=test_scan_upstream_with_other_name_takes_its_prs
  new_repo othername
  own_branch "$REPO" local-name
  add_origin "$REPO"
  git -C "$REPO" push -q origin local-name:remote-name
  git -C "$REPO" config branch.local-name.remote origin
  git -C "$REPO" config branch.local-name.merge refs/heads/remote-name
  gh_fixtures othername
  gh_scan "$REPO"
  eq "$t: control, no PR, no evidence" "$(r local-name)" no-evidence

  echo '[{"headRefName":"remote-name"}]' > "$GH_DIR/open.json"
  gh_scan "$REPO"
  kept "$t: open PR under the upstream name" bq local-name open-pr

  echo '[]' > "$GH_DIR/open.json"
  echo "[$(pr_json 1 remote-name "$(sha_of "$REPO" local-name)" MERGED)]" > "$GH_DIR/closed.json"
  gh_scan "$REPO"
  eq "$t: merged PR under the upstream name, verdict" "$(v local-name)" candidate
  eq "$t: merged PR under the upstream name, reasons" "$(r local-name)" pr-merged
}

# The main checkout's "copy" is the worktree's own file, so removing the worktree
# loses it.
test_scan_ignored_file_linked_into_worktree_is_kept() {
  local t=test_scan_ignored_file_linked_into_worktree_is_kept dirlink filelink
  new_repo linkedback
  dirlink="$TEST_ROOT/linkedback-dir"
  filelink="$TEST_ROOT/linkedback-file"
  exclude "$REPO" data .env
  merged_worktree "$REPO" dirlink "$dirlink"
  merged_worktree "$REPO" filelink "$filelink"
  put "$dirlink/data/notes"
  put "$filelink/.env"
  ln -s "$dirlink/data" "$REPO/data"
  ln -s "$filelink/.env" "$REPO/.env"
  reads_clean "$t" "$dirlink"
  reads_clean "$t" "$filelink"

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t: symlinked directory" wq "$dirlink" ignored-files
  noted "$t: symlinked directory" "$dirlink" data/notes
  kept "$t: symlinked file" wq "$filelink" ignored-files
  noted "$t: symlinked file" "$filelink" .env
}

test_scan_new_branch_on_old_commit_is_kept() {
  local t=test_scan_new_branch_on_old_commit_is_kept
  new_repo newbranch
  git -C "$REPO" branch old
  GIT_COMMITTER_DATE="@$(date +%s) +0000" git -C "$REPO" branch new
  commit_on "$REPO" "main moves on"

  scan "$REPO" --days 1

  eq "$t: exit 0" "$RC" 0
  eq "$t: control, a branch made 2 days ago is idle" "$(r old)" idle
  eq "$t: kept" "$(v new)" keep
  eq "$t: no evidence" "$(r new)" no-evidence
}

test_scan_recent_head_reflog_keeps_branch() {
  local t=test_scan_recent_head_reflog_keeps_branch now wt="$TEST_ROOT/headlog-wt"
  new_repo headlog
  own_branch "$REPO" quiet
  add_origin "$REPO"
  git -C "$REPO" worktree add -q "$wt" quiet
  scan "$REPO" --days 1
  eq "$t: control, idle before" "$(r quiet)" idle

  # Writes only the worktree's HEAD reflog; the branch's own stays 2 days old.
  now="@$(date +%s) +0000"
  GIT_COMMITTER_DATE="$now" git -C "$wt" switch -q --detach
  GIT_COMMITTER_DATE="$now" git -C "$wt" switch -q quiet

  scan "$REPO" --days 1

  eq "$t: exit 0" "$RC" 0
  eq "$t: worktree, no evidence" "$(wr "$wt")" no-evidence
  # A branch of a kept worktree names that, not its own missing evidence.
  eq "$t: branch kept" "$(r quiet)" worktree-kept
}

test_scan_operation_states_are_kept() {
  local t=test_scan_operation_states_are_kept n state other base="$TEST_ROOT/ops"
  new_repo ops
  commit_file "$REPO" main file one
  commit_file "$REPO" main file two
  git -C "$REPO" branch side HEAD~2
  commit_file "$REPO" side file side-one
  commit_file "$REPO" side extra side-two
  git -C "$REPO" switch -q main
  for n in merge pick revert sequence; do git -C "$REPO" worktree add -q -b "op-$n" "$base-$n" main; done
  git -C "$REPO" worktree add -q -b op-apply "$base-apply" side

  git -C "$base-merge" merge -q side > /dev/null 2>&1
  git -C "$base-pick" cherry-pick side~1 > /dev/null 2>&1
  git -C "$base-revert" revert --no-edit HEAD~1 > /dev/null 2>&1
  git -C "$base-sequence" cherry-pick side~1 side > /dev/null 2>&1
  echo resolved > "$base-sequence/file"
  git -C "$base-sequence" add file
  git -C "$base-sequence" commit -q -m resolved
  git -C "$base-apply" rebase -q --apply main > /dev/null 2>&1

  for n in merge:MERGE_HEAD pick:CHERRY_PICK_HEAD revert:REVERT_HEAD sequence:sequencer apply:rebase-apply; do
    state="${n#*:}"
    n="${n%:*}"
    eq "$t: fixture, $n leaves $state" \
      "$([ -e "$(git -C "$base-$n" rev-parse --path-format=absolute --git-path "$state")" ] && echo yes)" yes
  done
  for other in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    eq "$t: fixture, only the sequencer is left, not $other" \
      "$([ -e "$(git -C "$base-sequence" rev-parse --path-format=absolute --git-path "$other")" ] || echo absent)" \
      absent
  done

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  for n in merge pick revert sequence apply; do
    kept "$t: $n" wq "$base-$n" operation-in-progress
  done
  kept "$t: branch being rebased" bq op-apply operation-in-progress
}

# The non-ASCII name is spelled in bytes, so this file stays ASCII.
test_scan_escaped_non_ascii_cwd_keeps_worktree() {
  local t=test_scan_escaped_non_ascii_cwd_keeps_worktree wt dir="$TEST_ROOT/utflsof-bin"
  new_repo utfcwd
  wt="$TEST_ROOT/utfcwd-caf$(printf '\303\251')"
  merged_worktree "$REPO" done "$wt"
  mkdir "$dir"
  printf 'p1\nfcwd\nn%s\n' "$TEST_ROOT/utfcwd-caf\\xc3\\xa9" > "$dir/out"
  printf '#!/bin/sh\nexec cat "%s"\n' "$dir/out" > "$dir/lsof"
  chmod +x "$dir/lsof"
  eq "$t: fixture, the stub prints the escape" "$(grep -c 'caf\\xc3\\xa9$' "$dir/out")" 1

  PATH="$dir:$PATH" scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  kept "$t" wq "$wt" in-use
}

test_scan_upstream_not_on_origin_is_not_gone() {
  local t=test_scan_upstream_not_on_origin_is_not_gone
  new_repo otherupstream
  own_branch "$REPO" on-local
  own_branch "$REPO" on-second
  add_origin "$REPO"
  git -C "$REPO" branch parent main
  git -C "$REPO" config branch.on-local.remote .
  git -C "$REPO" config branch.on-local.merge refs/heads/parent
  git -C "$REPO" remote add second "$TEST_ROOT/otherupstream-second.git"
  git -C "$REPO" config branch.on-second.remote second
  git -C "$REPO" config branch.on-second.merge refs/heads/elsewhere

  scan "$REPO"

  eq "$t: exit 0" "$RC" 0
  eq "$t: local upstream" "$(r on-local)" no-evidence
  noted "$t: local upstream" on-local "upstream parent is not a branch on origin; upstream-gone not checked" bq
  eq "$t: second remote" "$(r on-second)" no-evidence
  noted "$t: second remote" on-second "upstream elsewhere is not a branch on origin; upstream-gone not checked" bq
}

test_scan_failed_stash_list_exits_1() {
  local t=test_scan_failed_stash_list_exits_1 dir="$TEST_ROOT/nostashlist-bin"
  new_repo nostashlist
  echo change >> "$REPO/file"
  git -C "$REPO" stash push -q
  scan "$REPO"
  eq "$t: control, scans with a working git" "$RC" 0
  failing_git "$dir" "stash list"

  PATH="$dir:$PATH" scan "$REPO"

  check_error "$t" 1
}

test_scan_missing_stash_reflog_exits_1() {
  local t=test_scan_missing_stash_reflog_exits_1
  new_repo nostashlog
  echo change >> "$REPO/file"
  git -C "$REPO" stash push -q
  mv "$REPO/.git/logs/refs/stash" "$TEST_ROOT/nostashlog-moved"
  eq "$t: fixture, the ref is there and the list is empty" \
    "$(git -C "$REPO" rev-parse --verify --quiet refs/stash > /dev/null && git -C "$REPO" stash list; echo "rc=$?")" \
    "rc=0"

  scan "$REPO"

  check_error "$t" 1
}

# --- run ----------------------------------------------------------------------

echo "castor stale-scan"

if [ -x "$SCAN" ]; then
  pass "stale-scan exists and is executable"
else
  fail "stale-scan exists and is executable ($SCAN)"
fi

# Every test_scan_ function, by name. Why: a test left off a hand-kept list never
# runs, and the suite still passes.
for t in $(compgen -A function test_scan_); do "$t"; done

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
