#!/usr/bin/env bash
# Tests for shared/pr-checklist:
#   pr-checklist sync <pr-number> [record.json]
# It writes the task section of an initiative into PR bodies. It edits live PR
# bodies, so bytes outside the markers are compared exactly. Every case runs in a
# temp git repo with origin/HEAD on main against a fake gh on PATH; no network.
# The fake keeps one JSON file per PR, logs every call, fails a chosen call on
# request and rejects any argument list outside the script's gh calls.
# In the sibling cases #7 is the synced PR unless the case says otherwise. Each
# case that expects a PR to be left alone also has a real sibling, so it cannot
# pass just because nothing was looked for.
# PR_CHECKLIST overrides the script path, so a reconcile step can point it at a
# deliberately broken copy to prove the tests can fail.
# "test-pr-checklist.sh demo" prints two synced PR bodies, then both again after
# one of the PRs merged, instead of testing.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PR_CHECKLIST="${PR_CHECKLIST:-$REPO_ROOT/shared/pr-checklist}"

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

# --- fake gh ------------------------------------------------------------------
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/gh-config"
cat > "$TEST_ROOT/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
# State: $FAKE_GH_STATE/{prs/<n>.json,login,calls.log,fail,next-body-<n>,search-lags}.
set -u
S="${FAKE_GH_STATE:?}"
FIELDS=number,state,body,baseRefName,headRefName,isCrossRepository,author,mergedAt
PARENT_FIELDS=number,baseRefName,headRefName,isCrossRepository,author,mergedAt
printf '%s\n' "$*" >> "$S/calls.log"

reject() {
  printf '%s\n' "$*" >> "${FAKE_GH_REJECTED:?}"
  echo "fake gh: unexpected arguments: $*" >&2
  exit 64
}
# $S/fail holds a glob matched against the whole argument list.
maybe_fail() {
  local pattern
  [ -f "$S/fail" ] || return 0
  pattern="$(cat "$S/fail")"
  # shellcheck disable=SC2254
  case "$*" in
    $pattern) echo "fake gh: HTTP 502: requested failure" >&2; exit 1 ;;
  esac
}
need_pr() {
  case "$1" in "" | *[!0-9]*) reject "not a PR number: $1" ;; esac
  [ -f "$S/prs/$1.json" ] || {
    echo "GraphQL: Could not resolve to a PullRequest with the number of $1." >&2
    exit 1
  }
}
# list <fields> <jq filter> [jq args...]: matching PRs, newest first.
list() {
  local fields="$1" filter="$2"
  shift 2
  cat "$S"/prs/*.json | jq -cs --arg fields "$fields" "$@" \
    "sort_by(-.number) | map(select($filter)) | map(. as \$pr
     | reduce (\$fields | split(\",\")[]) as \$k ({}; .[\$k] = \$pr[\$k]))"
}

case "${1:-} ${2:-}" in
  "api user")
    [ "$#" -eq 4 ] && [ "$3 $4" = "-q .login" ] || reject "$@"
    maybe_fail "$@"
    cat "$S/login"
    ;;
  "pr view")
    [ "$#" -eq 5 ] && [ "$4" = --json ] || reject "$@"
    [ "$5" = "$FIELDS" ] || [ "$5" = body ] || reject "$@"
    maybe_fail "$@"
    need_pr "$3"
    if [ "$5" = body ]; then
      # A one-shot edit by someone else, landing just before this fetch.
      if [ -f "$S/next-body-$3" ]; then
        jq --rawfile body "$S/next-body-$3" '.body = $body' "$S/prs/$3.json" > "$S/tmp.json"
        mv "$S/tmp.json" "$S/prs/$3.json"
        rm "$S/next-body-$3"
      fi
      jq -c '{body}' "$S/prs/$3.json"
    else
      jq -c . "$S/prs/$3.json"
    fi
    ;;
  "pr list")
    if [ "$#" -eq 10 ] && [ "$3 $4 $5 $7 $8 $9 ${10}" = "--state all --search --limit 100 --json $FIELDS" ]; then
      case "$6" in '"'?*'" in:body') ;; *) reject "$@" ;; esac
      term="${6#\"}"
      term="${term%\" in:body}"
      maybe_fail "$@"
      # search-lags: GitHub has not indexed any of the bodies yet.
      if [ -f "$S/search-lags" ]; then
        echo '[]'
      else
        list "$FIELDS" '.body | contains($term)' --arg term "$term"
      fi
    elif [ "$#" -eq 8 ] && [ "$3 $4 $5 $6 $7 $8" = "--state all --limit 30 --json $FIELDS" ]; then
      maybe_fail "$@"
      list "$FIELDS" true | jq -c '.[:30]'
    elif [ "$#" -eq 10 ] && [ "$3 $4 $5 $7 $8 $9 ${10}" = "--state merged --head --limit 100 --json $PARENT_FIELDS" ]; then
      maybe_fail "$@"
      list "$PARENT_FIELDS" '.state == "MERGED" and .headRefName == $head' --arg head "$6"
    else
      reject "$@"
    fi
    ;;
  "pr edit")
    [ "$#" -eq 5 ] && [ "$4" = --body-file ] && [ -f "$5" ] || reject "$@"
    maybe_fail "$@"
    need_pr "$3"
    jq --rawfile body "$5" '.body = $body' "$S/prs/$3.json" > "$S/tmp.json"
    mv "$S/tmp.json" "$S/prs/$3.json"
    echo "https://github.com/example/repo/pull/$3"
    ;;
  *) reject "$@" ;;
esac
FAKE_GH
chmod +x "$TEST_ROOT/bin/gh"

# No real gh and no personal git config can be reached from a case.
export PATH="$TEST_ROOT/bin:$PATH"
export GH_CONFIG_DIR="$TEST_ROOT/gh-config"
unset GH_TOKEN GITHUB_TOKEN GH_REPO
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
[ "$(command -v gh)" = "$TEST_ROOT/bin/gh" ] || { echo "fake gh is not first on PATH" >&2; exit 1; }

# --- fixtures -------------------------------------------------------------------
START='<!-- castor-tasks:start -->'
END='<!-- castor-tasks:end -->'
INIT='docs/projects/csv-export/tasks.md'
SLICES='[{"id":"Slice 1","title":"CSV writer"},
  {"id":"Slice 2","title":"Export endpoint"},
  {"id":"Slice 3","title":"Download button"},
  {"id":"Slice 4","title":"Email delivery"}]'

# A section written by an earlier run: same initiative, outdated list.
STALE_RECORD='<!-- castor-tasks {"initiative":"docs/projects/csv-export/tasks.md","at":"2020-01-01T00:00:00Z","tasks":[{"id":"Slice 1","title":"Old title","done":false}],"covers":[{"id":"Slice 1","title":"Old title"}],"partial":[]} -->'
STALE_SECTION="$START"$'\n'"$STALE_RECORD"$'\n## Tasks\n\nSTALE VISIBLE LINE\n'"$END"

CASE_NO=0
# new_case: fresh repo and fake gh state. Sets CASE, REPO and FAKE_GH_STATE.
new_case() {
  CASE_NO=$((CASE_NO + 1))
  CASE="$TEST_ROOT/case$CASE_NO"
  REPO="$CASE/repo"
  export FAKE_GH_STATE="$CASE/gh"
  mkdir -p "$FAKE_GH_STATE/prs"
  : > "$FAKE_GH_STATE/calls.log"
  echo me > "$FAKE_GH_STATE/login"
  git init -q "$REPO"
  git -C "$REPO" symbolic-ref HEAD refs/heads/main
  git -C "$REPO" -c user.name=test -c user.email=test@example.invalid \
    commit -q --allow-empty -m seed
  git -C "$REPO" remote add origin "$CASE/origin.git"
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}

# put_pr <n> <body> [state] [base] [head] [isCrossRepository] [author] [mergedAt]
put_pr() {
  printf '%s' "$2" > "$CASE/body.in"
  jq -n --argjson number "$1" --rawfile body "$CASE/body.in" \
    --arg state "${3:-OPEN}" --arg base "${4:-main}" --arg head "${5:-branch-$1}" \
    --argjson cross "${6:-false}" --arg author "${7:-me}" --arg merged "${8:-}" \
    '{number: $number, state: $state, body: $body, baseRefName: $base,
      headRefName: $head, isCrossRepository: $cross, author: {login: $author},
      mergedAt: (if $merged == "" then null else $merged end)}' \
    > "$FAKE_GH_STATE/prs/$1.json"
}

# edit_body <n> <jq filter over the body string> [jq args...]: a hand edit.
edit_body() {
  local f="$FAKE_GH_STATE/prs/$1.json" filter="$2"
  shift 2
  jq "$@" ".body |= ($filter)" "$f" > "$CASE/edit.json" && mv "$CASE/edit.json" "$f"
}

# record <initiative> <tasks> <covers> [partial]: writes a record file, sets REC.
record() {
  REC="$CASE/record.json"
  jq -n --arg initiative "$1" --argjson tasks "$2" --argjson covers "$3" \
    --argjson partial "${4:-[]}" \
    '{initiative: $initiative, tasks: $tasks, covers: $covers, partial: $partial}' > "$REC"
}

# run <args...>: runs the script in the case repo. Sets OUT, ERR and RC.
run() {
  RC=0
  OUT="$(cd "$REPO" && "$PR_CHECKLIST" "$@" 2>"$CASE/stderr.txt")" || RC=$?
  ERR="$(cat "$CASE/stderr.txt")"
}

# run_within <seconds> <args...>: run, but kill the script at the limit and set
# TIMED_OUT=1. set -m gives it its own process group, so the kill takes its jq
# too. Why: an orphaned jq keeps burning CPU after the suite ends, and macOS has
# no timeout(1).
run_within() {
  local limit="$1" pid waited=0
  shift
  TIMED_OUT=0
  set -m
  (cd "$REPO" && exec "$PR_CHECKLIST" "$@") >"$CASE/stdout.txt" 2>"$CASE/stderr.txt" &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$limit" ]; then
      TIMED_OUT=1
      kill -TERM -- "-$pid" 2>/dev/null
      sleep 1
      kill -KILL -- "-$pid" 2>/dev/null
      break
    fi
    sleep 1
    waited=$((waited + 1))
  done
  RC=0
  wait "$pid" 2>/dev/null || RC=$?
  OUT="$(cat "$CASE/stdout.txt")"
  ERR="$(cat "$CASE/stderr.txt")"
}

clear_calls() { : > "$FAKE_GH_STATE/calls.log"; }
fail_call() { printf '%s\n' "$1" > "$FAKE_GH_STATE/fail"; } # <glob over gh args>

# --- assertions: each records a reason on failure; finish prints one verdict ----
REASONS=""
begin() {
  REASONS=""
  OUT=""
  ERR=""
  RC=0
  export FAKE_GH_REJECTED="$TEST_ROOT/rejected.log"
  : > "$FAKE_GH_REJECTED"
}
check() { # <description> <command...>: passes when the command succeeds
  local desc="$1"
  shift
  "$@" >/dev/null 2>&1 || REASONS="$REASONS; $desc"
}
finish() { # <test name>
  if [ -s "$FAKE_GH_REJECTED" ]; then
    REASONS="$REASONS; gh calls outside the contract: $(tr '\n' '|' < "$FAKE_GH_REJECTED")"
  fi
  if [ -z "$REASONS" ]; then
    pass "$1"
  else
    fail "$1 (rc=$RC out=[$OUT] err=[$ERR]$REASONS)"
  fi
}

rc_is() { [ "$RC" -eq "$1" ]; }
out_has() { printf '%s\n' "$OUT" | grep -Fxq -- "$1"; }
out_lacks() { ! printf '%s\n' "$OUT" | grep -Fq -- "$1"; }
err_has() { printf '%s\n' "$ERR" | grep -Fxq -- "$1"; }
err_contains() { printf '%s\n' "$ERR" | grep -Fq -- "$1"; }
called() { grep -Fxq -- "$1" "$FAKE_GH_STATE/calls.log"; }
edited() { grep -q '^pr edit ' "$FAKE_GH_STATE/calls.log"; }
not_edited() { ! edited; }

# body_jq <n> <filter over {body, lines}> [jq args...]: true when the filter is.
# "lines" is the body split on newlines with any trailing \r removed.
body_jq() {
  local f="$FAKE_GH_STATE/prs/$1.json" filter="$2"
  shift 2
  jq -e "$@" "{body, lines: (.body | split(\"\\n\") | map(rtrimstr(\"\\r\")))} | $filter" "$f"
}
body_is() { body_jq "$1" '.body == $want' --arg want "$2"; }
body_has() { body_jq "$1" '.body | contains($want)' --arg want "$2"; }
body_lacks() { ! body_has "$1" "$2"; }
has_line() { body_jq "$1" '.lines | any(. == $want)' --arg want "$2"; }
line_times() { # <n> <line> <count>
  body_jq "$1" '([.lines[] | select(. == $want)] | length) == $count' \
    --arg want "$2" --argjson count "$3"
}
one_section() { line_times "$1" "$START" 1 && line_times "$1" "$END" 1; }

# visible_is <n> <text>: the lines of the last section between the record line
# and the end marker.
visible_is() {
  body_jq "$1" '.lines as $l
    | ([$l | to_entries[] | select(.value == $start) | .key] | last) as $s
    | ([$l | to_entries[] | select(.value == $end) | .key] | last) as $e
    | ($l[$s + 2:$e] | join("\n")) == $want' \
    --arg start "$START" --arg end "$END" --arg want "$2"
}

# record_line <n>: the last stored record line of the body.
RECORD_LINE='([.lines[] | select(startswith("<!-- castor-tasks {"))] | last)'
# record_jq <n> <filter over the stored record> [jq args...]
record_jq() {
  local n="$1" filter="$2"
  shift 2
  body_jq "$n" "$RECORD_LINE | ltrimstr(\"<!-- castor-tasks \") | rtrimstr(\" -->\") | fromjson | $filter" "$@"
}
# backdate <n>: makes the stored time old, so a rewrite that takes "now" shows
# even when both runs fall in the same second.
OLD_AT='2020-01-01T00:00:00Z'
backdate() {
  edit_body "$1" 'sub("\"at\":\\s*\"[^\"]*\""; "\"at\":\"" + $at + "\"")' --arg at "$OLD_AT"
}

# inserted_between <n> <head> <tail>: the body is head, the section, tail, with
# only newlines added around the section.
inserted_between() {
  body_jq "$1" '.body | startswith($head) and endswith($tail)
    and (.[($head | length):(length - ($tail | length))]
         | test("\\A\n*<!-- castor-tasks:start -->\n[\\s\\S]*\n<!-- castor-tasks:end -->\n+\\z"))' \
    --arg head "$2" --arg tail "$3"
}
# appended_after <n> <original>: the original bytes, then only the section.
appended_after() {
  body_jq "$1" '.body | startswith($orig)
    and (.[($orig | length):]
         | test("\\A\n*<!-- castor-tasks:start -->\n[\\s\\S]*\n<!-- castor-tasks:end -->\n*\\z"))' \
    --arg orig "$2" && one_section "$1"
}

# --- sibling helpers ------------------------------------------------------------
NEWER_AT='2021-01-01T00:00:00Z'
MERGED_AT='2026-01-01T00:00:00Z'

# member_body <n> <covers> [tasks] [at] [partial] [initiative]: a body holding a
# section as an earlier run left it. covers and partial take task IDs, or
# {id,title} objects for an entry the stored list words differently.
member_body() {
  local record
  record="$(jq -nc --arg initiative "${6:-$INIT}" --arg at "${4:-$OLD_AT}" \
    --argjson tasks "${3:-$SLICES}" --argjson covers "$2" --argjson partial "${5:-[]}" '
    def entries: map(. as $e | if type == "object" then .
      else ($tasks[] | select(.id == $e) | {id, title}) end);
    {initiative: $initiative, at: $at,
     tasks: ($tasks | map({id, title, done: (.done // false)})),
     covers: ($covers | entries), partial: ($partial | entries)}')"
  printf '## Summary\n\nWork of PR %s.\n\n%s\n<!-- castor-tasks %s -->\n## Tasks\n\nSTALE VISIBLE LINE\n%s\n\n## Testing\n\nran it\n' \
    "$1" "$START" "$record" "$END"
}

# outside_kept <n>: the bytes around a member_body section are as seeded.
outside_kept() {
  body_jq "$1" '.body | startswith($head) and endswith($tail)' \
    --arg head "## Summary"$'\n\n'"Work of PR $1."$'\n\n'"$START"$'\n' \
    --arg tail $'\n'"$END"$'\n\n## Testing\n\nran it' && one_section "$1"
}

# record_without_coverage <initiative> <tasks>: sets REC.
record_without_coverage() {
  REC="$CASE/record.json"
  jq -n --arg initiative "$1" --argjson tasks "$2" \
    '{initiative: $initiative, tasks: $tasks}' > "$REC"
}

# keep <n...>: snapshots PRs; untouched <n>: no edit was tried and nothing changed.
keep() {
  local n
  for n in "$@"; do cp "$FAKE_GH_STATE/prs/$n.json" "$CASE/keep-$n.json"; done
}
edited_pr() { grep -q "^pr edit $1 " "$FAKE_GH_STATE/calls.log"; }
untouched() { ! edited_pr "$1" && cmp -s "$CASE/keep-$1.json" "$FAKE_GH_STATE/prs/$1.json"; }
no_call() { ! grep -q -- "$1" "$FAKE_GH_STATE/calls.log"; } # <regex>
called_times() { [ "$(grep -Fxc -- "$1" "$FAKE_GH_STATE/calls.log")" -eq "$2" ]; }
edited_before_listing() { # <n>
  awk -v edit="^pr edit $1 " '$0 ~ edit { found = 1; exit } /^pr list / { exit }
    END { exit found ? 0 : 1 }' "$FAKE_GH_STATE/calls.log"
}
out_is() { [ "$OUT" = "$1" ]; }
line_matches() { body_jq "$1" '.lines | any(test($re))' --arg re "$2"; } # <n> <regex>

# --- landed helpers -------------------------------------------------------------
# Merge times after MERGED_AT, in order.
LATER_AT='2026-02-01T00:00:00Z'
LAST_AT='2026-03-01T00:00:00Z'
# merged_pr <n> <body> <mergedAt> [base] [isCrossRepository]: head is branch-<n>.
merged_pr() { put_pr "$1" "$2" MERGED "${4:-main}" "branch-$1" "${5:-false}" me "$3"; }
mark_merged() { # <n> <mergedAt>
  local f="$FAKE_GH_STATE/prs/$1.json"
  jq --arg at "$2" '.state = "MERGED" | .mergedAt = $at' "$f" > "$CASE/edit.json" \
    && mv "$CASE/edit.json" "$f"
}
no_origin_head() { git -C "$REPO" symbolic-ref --delete refs/remotes/origin/HEAD; }
# lookups <branch and a space, or ""> <count>: parent lookups made.
lookups() {
  [ "$(grep -c "^pr list --state merged --head $1" "$FAKE_GH_STATE/calls.log")" -eq "$2" ]
}

# --- cases ----------------------------------------------------------------------

test_sync_inserts_section_after_summary() {
  begin
  new_case
  local head=$'## Summary\n\nAdds the thing.\n\n' tail=$'## Problem\n\nIt broke.\n'
  put_pr 7 "$head$tail"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  check "section between Summary and Problem" inserted_between 7 "$head" "$tail"
  check "one section" one_section 7
  check "visible section" visible_is 7 '## Tasks

**Slice 2/4 · csv-export** (0 of 4 done)

- [ ] Slice 1: CSV writer
- [ ] Slice 2: Export endpoint · **this PR**
- [ ] Slice 3: Download button
- [ ] Slice 4: Email delivery'
  check "stored record" record_jq 7 '
    .initiative == $init
    and (.at | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z"))
    and .tasks == ($tasks | map(. + {done: false}))
    and .covers == [{id: "Slice 2", title: "Export endpoint"}]
    and .partial == []' --arg init "$INIT" --argjson tasks "$SLICES"
  finish "test_sync_inserts_section_after_summary"
}

test_sync_subheading_in_summary_stays_above_section() {
  begin
  new_case
  local head=$'## Summary\n\nText.\n\n### Detail\n\nMore.\n\n' tail=$'## Problem\n\nIt broke.\n'
  put_pr 7 "$head$tail"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "section before the next ## heading" inserted_between 7 "$head" "$tail"
  finish "test_sync_subheading_in_summary_stays_above_section"
}

test_sync_appends_without_summary() {
  begin
  local orig
  # With and without a final newline: the marker must still be a whole line.
  for orig in $'Plain text.\n\n## Problem\n\nIt broke.\n' $'## Problem\n\nNo final newline.'; do
    new_case
    put_pr 7 "$orig"
    record "$INIT" "$SLICES" '["Slice 2"]'
    run sync 7 "$REC"
    check "exit 0" rc_is 0
    check "stdout updated #7" out_has "pr-checklist: updated #7"
    check "original bytes, then the section [$orig]" appended_after 7 "$orig"
  done
  finish "test_sync_appends_without_summary"
}

test_sync_summary_is_last_heading_appends() {
  begin
  new_case
  local orig=$'## Summary\n\nOnly a summary.\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "section at the end" appended_after 7 "$orig"
  finish "test_sync_summary_is_last_heading_appends"
}

test_sync_empty_body_gets_section() {
  begin
  new_case
  put_pr 7 ""
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  check "body is only the section" appended_after 7 ""
  finish "test_sync_empty_body_gets_section"
}

test_sync_replaces_existing_section_only() {
  begin
  new_case
  # The section sits below Problem, where a fresh insert would not put it.
  local before=$'## Summary\n\nKeeps `ticks`, $HOME, $(true), a\\nb, caf\xc3\xa9.  \n\t- tab\n\n## Problem\n\nIt broke.\n\n'
  local after=$'\n\n## Testing\n\nran `x` \\ "quoted" 100% done\n\n\n'
  put_pr 7 "$before$STALE_SECTION$after"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  check "bytes before the markers" body_jq 7 '.body | startswith($want)' --arg want "$before$START"$'\n'
  check "bytes after the markers" body_jq 7 '.body | endswith($want)' --arg want $'\n'"$END$after"
  check "one section" one_section 7
  check "old list gone" body_lacks 7 "STALE VISIBLE LINE"
  check "new tag" has_line 7 "**Slice 2/4 · csv-export** (0 of 4 done)"
  finish "test_sync_replaces_existing_section_only"
}

test_sync_without_file_reuses_record_and_is_unchanged() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  check "old time planted" backdate 7
  cp "$FAKE_GH_STATE/prs/7.json" "$CASE/before.json"
  clear_calls
  run sync 7
  check "exit 0" rc_is 0
  check "stdout unchanged #7" out_has "pr-checklist: unchanged #7"
  check "nothing updated" out_lacks "pr-checklist: updated"
  check "no pr edit" not_edited
  check "stored PR unchanged" cmp -s "$CASE/before.json" "$FAKE_GH_STATE/prs/7.json"
  finish "test_sync_without_file_reuses_record_and_is_unchanged"
}

test_sync_without_record_reports_no_checklist() {
  begin
  new_case
  local orig=$'## Summary\n\nPlain.\n'
  put_pr 7 "$orig"
  run sync 7
  check "exit 0" rc_is 0
  check "stdout no checklist" out_has "pr-checklist: no checklist on #7"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_without_record_reports_no_checklist"
}

test_fenced_markers_are_left_alone() {
  begin
  local fence quoted head tail
  quoted="$START"$'\n'"$STALE_RECORD"$'\n## Tasks\n\n- [ ] Slice 1: Old title\n'"$END"
  tail=$'## Problem\n\nIt broke.\n'
  for fence in '```' '~~~'; do
    new_case
    head=$'## Summary\n\nThe section looks like this:\n\n'"${fence}markdown"$'\n'"$quoted"$'\n'"$fence"$'\n\n'
    put_pr 7 "$head$tail"

    run sync 7
    check "$fence: a quoted record is not a record" out_has "pr-checklist: no checklist on #7"
    check "$fence: no pr edit without a file" not_edited

    record "$INIT" "$SLICES" '["Slice 2"]'
    run sync 7 "$REC"
    check "$fence: exit 0" rc_is 0
    check "$fence: stdout updated #7" out_has "pr-checklist: updated #7"
    check "$fence: fenced text unchanged, real section outside" inserted_between 7 "$head" "$tail"
    check "$fence: the real record is the new one" record_jq 7 '.covers[0].id == "Slice 2"'
  done
  finish "test_fenced_markers_are_left_alone"
}

test_crlf_body_replaces_section() {
  begin
  new_case
  local before=$'## Summary\r\n\r\nx\r\n\r\n' tail=$'\r\n## Problem\r\n\r\nhuman text\r\n'
  local section="$START"$'\r\n'"$STALE_RECORD"$'\r\n## Tasks\r\n\r\nSTALE VISIBLE LINE\r\n'"$END"
  put_pr 7 "$before$section"$'\r\n'"$tail"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  check "one section" one_section 7
  check "old list gone" body_lacks 7 "STALE VISIBLE LINE"
  check "bytes before the markers" body_jq 7 '.body | startswith($want)' --arg want "$before$START"
  # The end marker's own \r is outside the section, so it is asserted with the tail.
  check "bytes after the markers" body_jq 7 '.body | endswith($want)' --arg want "$END"$'\r\n'"$tail"

  # The web editor saves the whole body with CRLF: the record must still read.
  edit_body 7 'gsub("\r\n"; "\n") | gsub("\n"; "\r\n")'
  run sync 7
  check "CRLF record: exit 0" rc_is 0
  check "CRLF record is found" out_lacks "no checklist"
  check "CRLF record: one section" one_section 7
  finish "test_crlf_body_replaces_section"
}

test_broken_markers_skip_with_warning() {
  begin
  local orig
  # Without a record line, then with one and no record file.
  new_case
  orig=$'## Summary\n\nx\n\n'"$START"$'\nhalf a section\n\n## Problem\n\nhuman text\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #7: broken markers"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"

  new_case
  orig=$'## Summary\n\nx\n\n'"$START"$'\n'"$STALE_RECORD"$'\n\n## Problem\n\nhuman text\n'
  put_pr 7 "$orig"
  run sync 7
  check "no file: exit 0" rc_is 0
  check "no file: warning" err_has "pr-checklist: skipped #7: broken markers"
  check "no file: no pr edit" not_edited
  check "no file: body unchanged" body_is 7 "$orig"
  finish "test_broken_markers_skip_with_warning"
}

test_sync_two_starts_before_end_skips_with_warning() {
  begin
  new_case
  # Replacing from the first start would delete the human text.
  local orig=$'## Summary\n\nx\n\n'"$START"$'\n\nhuman text\n\n'"$STALE_SECTION"$'\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #7: broken markers"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_two_starts_before_end_skips_with_warning"
}

test_sync_unclosed_fence_adds_one_section() {
  begin
  new_case
  local head=$'## Summary\n\nx\n\n' tail=$'```sh\nnever closed\n'
  put_pr 7 "$head$tail"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  run sync 7 "$REC"
  check "second run exit 0" rc_is 0
  check "second run unchanged" out_has "pr-checklist: unchanged #7"
  check "one start marker" line_times 7 "$START" 1
  check "section before the fence, other bytes kept" inserted_between 7 "$head" "$tail"
  finish "test_sync_unclosed_fence_adds_one_section"
}

test_body_over_limit_skips() {
  begin
  new_case
  local orig
  orig="$(printf '%65500s' '' | tr ' ' x)"
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #7: body over 65536 characters"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_body_over_limit_skips"
}

test_sync_body_at_limit_is_written_and_one_over_is_skipped() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  # Two-byte characters, so a byte count would skip a body that fits. An
  # uncovered title shows twice (record and list): one more letter adds 2.
  edit_body 7 '. + "\n" | . + ("é" * (65534 - length))'
  record "$INIT" "$(jq -c '.[3].title += "s"' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "at the limit: exit 0" rc_is 0
  check "at the limit: updated" out_has "pr-checklist: updated #7"
  check "at the limit: 65536 characters" body_jq 7 '(.body | length) == 65536'
  clear_calls
  record "$INIT" "$(jq -c '.[3].title += "ss"' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "over: exit 0" rc_is 0
  check "over: warning" err_has "pr-checklist: skipped #7: body over 65536 characters"
  check "over: no pr edit" not_edited
  finish "test_sync_body_at_limit_is_written_and_one_over_is_skipped"
}

test_done_flag_ticks_task() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$(jq -c '.[0].done = true' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "ticked line" has_line 7 "- [x] Slice 1: CSV writer"
  check "count in tag" has_line 7 "**Slice 2/4 · csv-export** (1 of 4 done)"
  check "other tasks unticked" has_line 7 "- [ ] Slice 3: Download button"
  check "done stored" record_jq 7 '[.tasks[].done] == [true, false, false, false]'
  finish "test_done_flag_ticks_task"
}

test_partial_marks_part_and_stays_unticked() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '[]' '["Slice 3"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "part mark" has_line 7 "- [ ] Slice 3: Download button · **this PR (part)**"
  check "tag from partial" has_line 7 "**Slice 3/4 · csv-export** (0 of 4 done)"
  check "stored partial" record_jq 7 \
    '.covers == [] and .partial == [{id: "Slice 3", title: "Download button"}]'
  finish "test_partial_marks_part_and_stays_unticked"
}

test_task_file_name_and_ids() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "docs/projects/a/bulk_import/tasks.md" \
    '[{"id":"T1","title":"Read the file"},{"id":"T2","title":"Import rows"}]' '["T2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "tag" has_line 7 "**T2 · bulk_import** (0 of 2 done)"
  check "uncovered line" has_line 7 "- [ ] T1: Read the file"
  check "covered line" has_line 7 "- [ ] T2: Import rows · **this PR**"
  finish "test_task_file_name_and_ids"
}

test_plan_file_name_drops_date_and_extension() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "docs/castor/plans/2026-01-02-retry-queue.md" \
    '[{"id":"Task 1","title":"Add"},{"id":"Task 2","title":"Wire"}]' '["Task 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "tag" has_line 7 "**Task 1 · retry-queue** (0 of 2 done)"
  finish "test_plan_file_name_drops_date_and_extension"
}

test_item_without_id_shows_title_only() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" '[{"id":"Write docs","title":"Write docs"}]' '["Write docs"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "title once" has_line 7 "- [ ] Write docs · **this PR**"
  finish "test_item_without_id_shows_title_only"
}

test_title_mention_and_closing_keyword_are_neutralised() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" '[{"id":"Slice 1","title":"bump @types/node, fixes #5"}]' '["Slice 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  local got
  got="$(jq -r .body "$FAKE_GH_STATE/prs/7.json" | grep -F -- '- [ ] Slice 1: ')"
  check "mention in backticks, got: $got" body_jq 7 \
    '.lines | any(startswith("- [ ] Slice 1: ") and contains("`@types/node`"))'
  check "issue number in backticks, got: $got" body_jq 7 \
    '.lines | any(startswith("- [ ] Slice 1: ") and contains("`#5`"))'
  check "record line holds no raw @ or #" body_jq 7 "$RECORD_LINE | test(\"[@#]\") | not"
  check "record keeps the title" record_jq 7 '.tasks[0].title == "bump @types/node, fixes #5"'
  finish "test_title_mention_and_closing_keyword_are_neutralised"
}

test_title_newline_and_comment_opener_are_flattened() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" '[{"id":"Slice 1","title":"first\n<!-- castor-tasks:end -->"}]' '["Slice 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "one section" one_section 7
  check "title on one line, no comment opener" body_jq 7 \
    '.lines | any(startswith("- [ ] Slice 1: first") and contains("castor-tasks:end")
                  and (contains("<!--") | not) and endswith("**this PR**"))'
  clear_calls
  run sync 7
  check "record still reads" out_has "pr-checklist: unchanged #7"
  check "no pr edit" not_edited
  finish "test_title_newline_and_comment_opener_are_flattened"
}

test_record_round_trips_hostile_title() {
  begin
  new_case
  local title='a --> "b" \ c'
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$(jq -nc --arg t "$title" '[{id: "Slice 1", title: $t}]')" '["Slice 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "record line ends with its only -->" body_jq 7 \
    "$RECORD_LINE | endswith(\" -->\") and (split(\"-->\") | length) == 2"
  check "record line holds no raw < or > inside" body_jq 7 \
    "$RECORD_LINE | .[4:-3] | test(\"[<>]\") | not"
  check "title stored exactly" record_jq 7 \
    '.tasks[0].title == $t and .covers[0].title == $t' --arg t "$title"
  check "visible title" has_line 7 "- [ ] Slice 1: $title · **this PR**"
  clear_calls
  run sync 7
  check "second run exit 0" rc_is 0
  check "second run unchanged" out_has "pr-checklist: unchanged #7"
  check "no pr edit" not_edited
  finish "test_record_round_trips_hostile_title"
}

test_sync_view_failure_exits_1() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  fail_call 'pr view *'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "gh message shown" err_contains "fake gh: HTTP 502: requested failure"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_view_failure_exits_1"
}

test_sync_body_refetch_failure_exits_1() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  fail_call 'pr view 7 --json body'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_body_refetch_failure_exits_1"
}

test_sync_rewrites_the_freshly_fetched_body() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n' newer=$'## Summary\n\nx, edited by hand meanwhile\n'
  put_pr 7 "$orig"
  printf '%s' "$newer" > "$FAKE_GH_STATE/next-body-7"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "the hand edit survives" appended_after 7 "$newer"
  finish "test_sync_rewrites_the_freshly_fetched_body"
}

test_sync_edit_failure_exits_1() {
  begin
  new_case
  # A stored record, so #7 is written once however siblings are handled.
  local orig=$'## Summary\n\nx\n\n'"$STALE_SECTION"$'\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  fail_call 'pr edit *'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "names the PR" err_has "pr-checklist: failed to update: #7"
  check "not reported updated" out_lacks "pr-checklist: updated #7"
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_edit_failure_exits_1"
}

test_tag_lists_several_slices() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2","Slice 3"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "tag" has_line 7 "**Slice 2,3/4 · csv-export** (0 of 4 done)"
  check "first covered line" has_line 7 "- [ ] Slice 2: Export endpoint · **this PR**"
  check "second covered line" has_line 7 "- [ ] Slice 3: Download button · **this PR**"
  finish "test_tag_lists_several_slices"
}

test_second_run_with_same_file_does_not_edit() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  check "old time planted" backdate 7
  cp "$FAKE_GH_STATE/prs/7.json" "$CASE/before.json"
  clear_calls
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout unchanged #7" out_has "pr-checklist: unchanged #7"
  check "nothing updated" out_lacks "pr-checklist: updated"
  check "no pr edit" not_edited
  check "stored time kept" cmp -s "$CASE/before.json" "$FAKE_GH_STATE/prs/7.json"
  finish "test_second_run_with_same_file_does_not_edit"
}

test_sync_changed_tasks_take_a_new_time() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  check "old time planted" backdate 7
  record "$INIT" "$(jq -c '.[0].done = true' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  check "new time" record_jq 7 '.at > $old' --arg old "$OLD_AT"
  finish "test_sync_changed_tasks_take_a_new_time"
}

test_fork_pr_record_without_file_is_skipped() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n\n'"$STALE_SECTION"$'\n'
  put_pr 7 "$orig" OPEN main their-branch true stranger
  run sync 7
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #7: fork PR by another author"
  check "asks who the gh user is" called "api user -q .login"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_fork_pr_record_without_file_is_skipped"
}

test_sync_own_fork_pr_record_without_file_is_trusted() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n\n'"$STALE_SECTION"$'\n' OPEN main my-branch true me
  run sync 7
  check "exit 0" rc_is 0
  check "list regenerated from the record" has_line 7 "- [ ] Slice 1: Old title · **this PR**"
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  finish "test_sync_own_fork_pr_record_without_file_is_trusted"
}

test_sync_user_lookup_failure_exits_1() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n\n'"$STALE_SECTION"$'\n'
  put_pr 7 "$orig" OPEN main their-branch true stranger
  fail_call 'api user *'
  run sync 7
  check "exit 1" rc_is 1
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_user_lookup_failure_exits_1"
}

# invalid <label> <record file content>
invalid() {
  local orig=$'## Summary\n\nx\n'
  new_case
  put_pr 7 "$orig"
  printf '%s\n' "$2" > "$CASE/record.json"
  run sync 7 "$CASE/record.json"
  check "$1: exit 2 (got $RC)" rc_is 2
  check "$1: no pr edit" not_edited
  check "$1: body unchanged" body_is 7 "$orig"
}

test_invalid_record_exits_2() {
  begin
  local t='"tasks":[{"id":"A","title":"a"},{"id":"B","title":"b"}]'
  local i='"initiative":"docs/i/tasks.md"'
  local c='"covers":["A"],"partial":[]'
  invalid "missing initiative" "{$t,$c}"
  invalid "empty initiative" "{\"initiative\":\"\",$t,$c}"
  invalid "quote in initiative" "{\"initiative\":\"docs/a\\\"b/tasks.md\",$t,$c}"
  invalid "two-line initiative" "{\"initiative\":\"docs/a\\nb/tasks.md\",$t,$c}"
  invalid "absolute initiative" "{\"initiative\":\"/docs/i/tasks.md\",$t,$c}"
  invalid "no tasks" "{$i,\"tasks\":[],$c}"
  invalid "empty id" "{$i,\"tasks\":[{\"id\":\"A\",\"title\":\"a\"},{\"id\":\"\",\"title\":\"b\"}],$c}"
  invalid "empty title" "{$i,\"tasks\":[{\"id\":\"A\",\"title\":\"\"}],$c}"
  invalid "duplicate id" "{$i,\"tasks\":[{\"id\":\"A\",\"title\":\"a\"},{\"id\":\"A\",\"title\":\"b\"}],$c}"
  invalid "unknown covers id" "{$i,$t,\"covers\":[\"Z\"],\"partial\":[]}"
  invalid "unknown partial id" "{$i,$t,\"covers\":[\"A\"],\"partial\":[\"Z\"]}"
  invalid "id in both" "{$i,$t,\"covers\":[\"A\"],\"partial\":[\"A\"]}"
  invalid "both empty" "{$i,$t,\"covers\":[],\"partial\":[]}"
  invalid "not JSON" "initiative: docs/i/tasks.md"
  finish "test_invalid_record_exits_2"
}

# bad_usage <label> <args...>
bad_usage() {
  local label="$1"
  shift
  run "$@"
  check "$label: exit 2 (got $RC)" rc_is 2
  check "$label: no pr edit" not_edited
}

test_sync_bad_arguments_exits_2() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2"]'
  bad_usage "no arguments"
  bad_usage "unknown command" refresh 7
  bad_usage "no PR number" sync
  bad_usage "PR not a number" sync seven "$REC"
  bad_usage "extra argument" sync 7 "$REC" extra
  bad_usage "record file missing" sync 7 "$CASE/absent.json"
  finish "test_sync_bad_arguments_exits_2"
}

# --- sibling cases --------------------------------------------------------------

test_open_siblings_link_each_other() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  # #8 holds a shorter, older list: the run's list must replace it.
  put_pr 8 "$(member_body 8 '["Slice 3"]' "$(jq -c '.[:3]' <<<"$SLICES")")"
  record "$INIT" "$SLICES" '["Slice 2"]'
  # No PR is merged, so an unknown base must not matter.
  no_origin_head
  run sync 7 "$REC"
  check "exit 0 without origin/HEAD" rc_is 0
  check "no parent lookup" lookups "" 0
  check "one line per PR" out_is $'pr-checklist: updated #7\npr-checklist: updated #8'
  check "#7 section" visible_is 7 '## Tasks

**Slice 2/4 · csv-export** (0 of 4 done)

- [ ] Slice 1: CSV writer
- [ ] Slice 2: Export endpoint · **this PR**
- [ ] Slice 3: Download button · #8 in review
- [ ] Slice 4: Email delivery'
  check "#8 section" visible_is 8 '## Tasks

**Slice 3/4 · csv-export** (0 of 4 done)

- [ ] Slice 1: CSV writer
- [ ] Slice 2: Export endpoint · #7 in review
- [ ] Slice 3: Download button · **this PR**
- [ ] Slice 4: Email delivery'
  check "#8 keeps its coverage" record_jq 8 \
    '.covers == [{id: "Slice 3", title: "Download button"}] and .partial == []'
  check "#8 holds the new list, newly timed" record_jq 8 \
    '(.tasks | length) == 4 and .at > $old' --arg old "$OLD_AT"
  check "#8 bytes outside the markers" outside_kept 8
  check "no user lookup without a fork" no_call '^api user'
  finish "test_open_siblings_link_each_other"
}

test_links_are_in_pr_number_order() {
  begin
  new_case
  put_pr 5 "$(member_body 5 '["Slice 2"]')"
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 9 "$(member_body 9 '[]' "$SLICES" "$OLD_AT" '["Slice 2"]')"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "<pr> first, then siblings by number" out_is \
    $'pr-checklist: updated #7\npr-checklist: updated #5\npr-checklist: updated #9'
  check "#7 line" has_line 7 \
    "- [ ] Slice 2: Export endpoint · #5 in review · **this PR** · #9 in review"
  check "#5 line" has_line 5 \
    "- [ ] Slice 2: Export endpoint · **this PR** · #7 in review · #9 in review"
  check "#9 line" has_line 9 \
    "- [ ] Slice 2: Export endpoint · #5 in review · #7 in review · **this PR (part)**"
  check "#9 stays partial" record_jq 9 \
    '.covers == [] and .partial == [{id: "Slice 2", title: "Export endpoint"}]'
  finish "test_links_are_in_pr_number_order"
}

test_merged_sibling_ticks_task() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT"
  record "$INIT" "$(jq -c '.[0].done = true' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #8" out_has "pr-checklist: updated #8"
  check "ticked on #7" has_line 7 "- [x] Slice 3: Download button · #8"
  check "ticked on #8, still this PR" has_line 8 "- [x] Slice 3: Download button · **this PR**"
  check "open PR's task unticked" has_line 8 "- [ ] Slice 2: Export endpoint · #7 in review"
  check "#7 counts both ticks" has_line 7 "**Slice 2/4 · csv-export** (2 of 4 done)"
  check "#8 counts both ticks" has_line 8 "**Slice 3/4 · csv-export** (2 of 4 done)"
  # A computed tick written into the record could never be undone.
  check "#7 stores the source's done" record_jq 7 '[.tasks[].done] == [true, false, false, false]'
  check "#8 stores the source's done" record_jq 8 '[.tasks[].done] == [true, false, false, false]'
  check "#8 bytes outside the markers" outside_kept 8
  finish "test_merged_sibling_ticks_task"
}

test_merged_partial_does_not_tick() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  merged_pr 8 "$(member_body 8 '[]' "$SLICES" "$OLD_AT" '["Slice 3"]')" "$MERGED_AT"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "linked, unticked" has_line 7 "- [ ] Slice 3: Download button · #8"
  check "unticked on #8" has_line 8 "- [ ] Slice 3: Download button · **this PR (part)**"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (0 of 4 done)"
  finish "test_merged_partial_does_not_tick"
}

test_child_merged_into_open_parent_waits() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" branch-7
  merged_pr 9 "$(member_body 9 '["Slice 4"]')" "$MERGED_AT" branch-7
  run sync 7
  check "exit 0" rc_is 0
  check "#8 waits" has_line 7 "- [ ] Slice 3: Download button · #8 waiting on parent"
  check "#9 waits" has_line 7 "- [ ] Slice 4: Email delivery · #9 waiting on parent"
  check "own line stays this PR" has_line 8 "- [ ] Slice 3: Download button · **this PR**"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (0 of 4 done)"
  check "shared parent branch asked once" lookups "branch-7 " 1
  check "no other branch asked" lookups "" 1
  finish "test_child_merged_into_open_parent_waits"
}

test_child_ticks_after_parent_lands() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" branch-7
  run sync 7
  check "first run exit 0" rc_is 0
  check "waiting first" has_line 7 "- [ ] Slice 3: Download button · #8 waiting on parent"
  mark_merged 7 "$LATER_AT"
  clear_calls
  run sync 7
  check "exit 0" rc_is 0
  check "child ticked on the parent" has_line 7 "- [x] Slice 3: Download button · #8"
  check "merged <pr> stays this PR" has_line 7 "- [x] Slice 2: Export endpoint · **this PR**"
  check "parent ticked on the child" has_line 8 "- [x] Slice 2: Export endpoint · #7"
  check "child ticked on itself" has_line 8 "- [x] Slice 3: Download button · **this PR**"
  check "count" has_line 8 "**Slice 3/4 · csv-export** (2 of 4 done)"
  check "<pr> as parent needs no lookup" lookups "" 0
  finish "test_child_ticks_after_parent_lands"
}

test_parent_chain_of_two_lands() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" branch-3
  merged_pr 3 "no checklist" "$LATER_AT" branch-2
  merged_pr 2 "no checklist" "$LAST_AT"
  # Push both parents out of the recent list, so only a lookup can find them.
  local n
  for n in $(seq 100 129); do put_pr "$n" "unrelated"; done
  run sync 7
  check "exit 0" rc_is 0
  check "ticked" has_line 7 "- [x] Slice 3: Download button · #8"
  check "parent asked once" lookups "branch-3 " 1
  check "grandparent asked once" lookups "branch-2 " 1
  check "nothing else asked" lookups "" 2
  finish "test_parent_chain_of_two_lands"
}

test_parent_already_held_needs_no_lookup() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" branch-9
  merged_pr 9 "$(member_body 9 '["Slice 4"]')" "$LATER_AT"
  run sync 7
  check "exit 0" rc_is 0
  check "child ticked" has_line 7 "- [x] Slice 3: Download button · #8"
  check "parent ticked" has_line 7 "- [x] Slice 4: Email delivery · #9"
  check "no parent lookup" lookups "" 0
  finish "test_parent_already_held_needs_no_lookup"
}

# parent_does_not_count <child mergedAt> <parent mergedAt> <parent isCrossRepository>:
# #3, merged into main, has the head #8 merged into.
parent_does_not_count() {
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$1" branch-3
  merged_pr 3 "no checklist" "$2" main "$3"
  run sync 7
  check "exit 0" rc_is 0
  check "waiting" has_line 7 "- [ ] Slice 3: Download button · #8 waiting on parent"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (0 of 4 done)"
  check "branch asked once" lookups "branch-3 " 1
}

test_old_parent_merged_before_child_does_not_count() {
  begin
  parent_does_not_count "$LATER_AT" "$MERGED_AT" false
  finish "test_old_parent_merged_before_child_does_not_count"
}

test_fork_parent_does_not_count() {
  begin
  parent_does_not_count "$MERGED_AT" "$LATER_AT" true
  finish "test_fork_parent_does_not_count"
}

test_failed_parent_lookup_leaves_siblings_untouched() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" branch-3
  put_pr 9 "$(member_body 9 '["Slice 4"]')"
  keep 7 8 9
  fail_call 'pr list --state merged --head *'
  run sync 7
  check "exit 1" rc_is 1
  check "the lookup was tried" lookups "branch-3 " 1
  check "gh message shown" err_contains "fake gh: HTTP 502: requested failure"
  check "no pr edit" not_edited
  check "#7 unchanged" untouched 7
  check "#8 unchanged" untouched 8
  check "#9 unchanged" untouched 9
  finish "test_failed_parent_lookup_leaves_siblings_untouched"
}

test_unknown_base_exits_1() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT"
  keep 7 8
  no_origin_head
  run sync 7
  check "exit 1" rc_is 1
  check "names base_branch" err_contains "base_branch"
  check "names set-head" err_contains "git remote set-head"
  check "no pr edit" not_edited
  check "#7 unchanged" untouched 7
  check "#8 unchanged" untouched 8
  finish "test_unknown_base_exits_1"
}

# Two non-base branches merged into each other in turn, nothing in the base yet.
# 36 merges: a walk of every parent path takes minutes at that depth even if the
# held PRs are first de-duplicated; one visit per PR takes no visible time.
test_back_and_forth_merges_finish_quickly() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" dev
  local i head base
  for i in $(seq 1 36); do
    head=staging base=dev
    [ $((i % 2)) -eq 0 ] || head=dev base=staging
    put_pr $((100 + i)) "no checklist" MERGED "$base" "$head" false me \
      "$(printf '2026-02-01T00:00:%02dZ' "$i")"
  done
  run_within 30 sync 7
  check "finished within 30 s" [ "$TIMED_OUT" -eq 0 ]
  check "exit 0" rc_is 0
  check "waiting" has_line 7 "- [ ] Slice 3: Download button · #8 waiting on parent"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (0 of 4 done)"
  finish "test_back_and_forth_merges_finish_quickly"
}

test_merged_into_configured_base_ticks_task() {
  begin
  new_case
  # origin/HEAD stays on main, so only the configured name can tick this.
  mkdir -p "$REPO/.claude"
  echo 'base_branch: develop' > "$REPO/.claude/castor.yaml"
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" develop
  run sync 7
  check "exit 0" rc_is 0
  check "ticked" has_line 7 "- [x] Slice 3: Download button · #8"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (1 of 4 done)"
  check "no parent lookup" lookups "" 0
  finish "test_merged_into_configured_base_ticks_task"
}

# parent_chain <length>: #8 merged into branch-11, then #11 onward each merged
# later into the next one's branch, the last into main. 30 newer PRs push the
# parents out of the recent list, so each level costs one lookup.
parent_chain() {
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  merged_pr 8 "$(member_body 8 '["Slice 3"]')" "$MERGED_AT" branch-11
  local n base last=$((10 + $1))
  for n in $(seq 11 "$last"); do
    base="branch-$((n + 1))"
    [ "$n" -ne "$last" ] || base=main
    merged_pr "$n" "no checklist" "2026-02-01T00:00:${n}Z" "$base"
  done
  for n in $(seq 100 129); do put_pr "$n" "unrelated"; done
  run sync 7
  check "$1 parents: exit 0" rc_is 0
  check "$1 parents: ten lookups" lookups "" 10
  check "$1 parents: tenth branch asked" lookups "branch-20 " 1
}

test_parent_lookups_stop_at_10_levels() {
  begin
  parent_chain 10
  check "10 parents: ticked" has_line 7 "- [x] Slice 3: Download button · #8"
  parent_chain 11
  check "11 parents: eleventh branch not asked" lookups "branch-21 " 0
  check "11 parents: waiting" has_line 7 \
    "- [ ] Slice 3: Download button · #8 waiting on parent"
  finish "test_parent_lookups_stop_at_10_levels"
}

test_removed_merged_task_is_ticked() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  merged_pr 8 "$(member_body 8 '["Slice 4"]')" "$MERGED_AT"
  record "$INIT" "$(jq -c '.[:3]' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "appended and ticked" has_line 7 "- [x] Slice 4: Email delivery · #8"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (1 of 4 done)"
  check "stored unticked" record_jq 7 \
    '.tasks[3] == {id: "Slice 4", title: "Email delivery", done: false}'
  finish "test_removed_merged_task_is_ticked"
}

test_closed_pr_is_ignored() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  # Newer list with an extra task: a closed PR must not supply it.
  put_pr 8 "$(member_body 8 '["Slice 3"]' \
    "$(jq -c '. + [{id: "Slice 5", title: "Abandoned idea"}]' <<<"$SLICES")" "$NEWER_AT")" CLOSED
  put_pr 9 "$(member_body 9 '["Slice 4"]')"
  keep 8
  run sync 7
  check "exit 0" rc_is 0
  check "open sibling linked" has_line 7 "- [ ] Slice 4: Email delivery · #9 in review"
  check "no #8 on #7" body_lacks 7 "#8"
  check "no #8 on #9" body_lacks 9 "#8"
  check "closed PR's task absent" body_lacks 7 "Abandoned idea"
  check "#8 not edited" untouched 8
  check "no output for #8" out_lacks "#8"
  finish "test_closed_pr_is_ignored"
}

test_fork_pr_is_ignored_unless_own() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  put_pr 9 "$(member_body 9 '["Slice 3"]' \
    "$(jq -c '. + [{id: "Slice 5", title: "Injected title"}]' <<<"$SLICES")" "$NEWER_AT")" \
    OPEN main their-branch true stranger
  put_pr 10 "$(member_body 10 '["Slice 4"]')" OPEN main my-branch true me
  keep 9
  run sync 7
  check "exit 0" rc_is 0
  check "own fork listed" has_line 7 "- [ ] Slice 4: Email delivery · #10 in review"
  check "own fork rewritten" has_line 10 "- [ ] Slice 4: Email delivery · **this PR**"
  check "stranger's fork not linked" has_line 7 "- [ ] Slice 3: Download button"
  check "no #9 on #7" body_lacks 7 "#9"
  check "stranger's title not on #7" body_lacks 7 "Injected title"
  check "stranger's title not on #10" body_lacks 10 "Injected title"
  check "#9 not edited" untouched 9
  check "no output for #9" out_lacks "#9"
  finish "test_fork_pr_is_ignored_unless_own"
}

test_user_lookup_happens_once_with_two_fork_siblings() {
  begin
  local own_is_fork
  for own_is_fork in false true; do
    new_case
    put_pr 7 "$(member_body 7 '["Slice 2"]')" OPEN main branch-7 "$own_is_fork" me
    put_pr 8 "$(member_body 8 '["Slice 3"]')" OPEN main their-branch true stranger
    put_pr 9 "$(member_body 9 '["Slice 4"]')" OPEN main my-branch true me
    run sync 7
    check "fork <pr> $own_is_fork: exit 0" rc_is 0
    check "fork <pr> $own_is_fork: own fork linked" has_line 7 \
      "- [ ] Slice 4: Email delivery · #9 in review"
    check "fork <pr> $own_is_fork: one lookup" called_times "api user -q .login" 1
  done
  finish "test_user_lookup_happens_once_with_two_fork_siblings"
}

test_untrusted_pr_without_file_edits_no_sibling() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')" OPEN main their-branch true stranger
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  keep 7 8
  run sync 7
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #7: fork PR by another author"
  check "#7 not edited" untouched 7
  check "#8 not edited" untouched 8
  finish "test_untrusted_pr_without_file_edits_no_sibling"
}

test_newest_list_wins() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  put_pr 8 "$(member_body 8 '["Slice 3"]' \
    "$(jq -c '. + [{id: "Slice 5", title: "Audit log"}]' <<<"$SLICES")" "$NEWER_AT")"
  run sync 7
  check "exit 0" rc_is 0
  check "#7 takes the newer list" visible_is 7 '## Tasks

**Slice 2/5 · csv-export** (0 of 5 done)

- [ ] Slice 1: CSV writer
- [ ] Slice 2: Export endpoint · **this PR**
- [ ] Slice 3: Download button · #8 in review
- [ ] Slice 4: Email delivery
- [ ] Slice 5: Audit log'
  check "the list keeps its own time" record_jq 7 '.at == $at' --arg at "$NEWER_AT"
  check "#8 keeps the time too" record_jq 8 '.at == $at' --arg at "$NEWER_AT"
  check "#7 keeps its coverage" record_jq 7 '[.covers[].id] == ["Slice 2"]'
  finish "test_newest_list_wins"
}

test_new_pr_with_same_list_keeps_stored_time() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "#8 rewritten" out_has "pr-checklist: updated #8"
  # #7's own early write must not count as the stored list.
  check "#7 takes the stored time" record_jq 7 '.at == $at' --arg at "$OLD_AT"
  check "#8 keeps the stored time" record_jq 8 '.at == $at' --arg at "$OLD_AT"
  finish "test_new_pr_with_same_list_keeps_stored_time"
}

test_recent_list_covers_search_lag() {
  begin
  new_case
  : > "$FAKE_GH_STATE/search-lags"
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "#8 linked" has_line 7 "- [ ] Slice 3: Download button · #8 in review"
  check "#8 rewritten" has_line 8 "- [ ] Slice 2: Export endpoint · #7 in review"
  check "searched for the initiative" called \
    "pr list --state all --search \"$INIT\" in:body --limit 100 --json number,state,body,baseRefName,headRefName,isCrossRepository,author,mergedAt"
  finish "test_recent_list_covers_search_lag"
}

test_search_finds_sibling_older_than_recent_list() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  local n
  for n in $(seq 100 129); do put_pr "$n" "unrelated"; done
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "#8 linked" has_line 7 "- [ ] Slice 3: Download button · #8 in review"
  check "only #7 and #8 written" out_is $'pr-checklist: updated #7\npr-checklist: updated #8'
  check "no unrelated PR edited" no_call '^pr edit 1[0-9][0-9] '
  finish "test_search_finds_sibling_older_than_recent_list"
}

test_mention_without_record_is_ignored() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "## Summary"$'\n\n'"Follows up on $INIT, Slice 3."$'\n'
  # A body that quotes the format is a mention too.
  put_pr 10 $'## Summary\n\n```markdown\n'"$(member_body 10 '["Slice 4"]')"$'\n```\n'
  put_pr 9 "$(member_body 9 '["Slice 3"]')"
  keep 8 10
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "real sibling linked" has_line 7 "- [ ] Slice 3: Download button · #9 in review"
  check "no #8 on #7" body_lacks 7 "#8"
  check "no #10 on #7" body_lacks 7 "#10"
  check "#8 not edited" untouched 8
  check "#10 not edited" untouched 10
  check "no output for them" out_is $'pr-checklist: updated #7\npr-checklist: updated #9'
  finish "test_mention_without_record_is_ignored"
}

test_different_initiative_is_not_edited() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  # It names our path in prose, so the search returns it as well.
  put_pr 11 "$(member_body 11 '["Slice 4"]' \
    "$(jq -c '. + [{id: "Slice 5", title: "Foreign task"}]' <<<"$SLICES")" "$NEWER_AT" '[]' \
    'docs/projects/other/tasks.md')"$'\n\n'"Unlike $INIT."
  keep 11
  run sync 7
  check "exit 0" rc_is 0
  check "real sibling linked" has_line 7 "- [ ] Slice 3: Download button · #8 in review"
  check "no #11 on #7" body_lacks 7 "#11"
  check "its list is not used" body_lacks 7 "Foreign task"
  check "#11 not edited" untouched 11
  check "no output for #11" out_lacks "#11"
  finish "test_different_initiative_is_not_edited"
}

test_open_stacked_child_is_in_review() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')" OPEN branch-7
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "listed in review, unticked" has_line 7 "- [ ] Slice 3: Download button · #8 in review"
  check "parent unticked on the child" has_line 8 "- [ ] Slice 2: Export endpoint · #7 in review"
  check "count" has_line 7 "**Slice 2/4 · csv-export** (0 of 4 done)"
  finish "test_open_stacked_child_is_in_review"
}

# three_members: #7, #8 and #9, each with a stored record.
three_members() {
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  put_pr 9 "$(member_body 9 '["Slice 4"]')"
}

test_one_failed_edit_still_updates_others() {
  begin
  new_case
  three_members
  keep 8
  fail_call 'pr edit 8 *'
  run sync 7
  check "exit 1" rc_is 1
  check "names #8 only" err_has "pr-checklist: failed to update: #8"
  check "the others reported" out_is $'pr-checklist: updated #7\npr-checklist: updated #9'
  check "#7 updated" body_lacks 7 "STALE VISIBLE LINE"
  check "#9 updated" body_lacks 9 "STALE VISIBLE LINE"
  check "#8 unchanged" cmp -s "$CASE/keep-8.json" "$FAKE_GH_STATE/prs/8.json"
  finish "test_one_failed_edit_still_updates_others"
}

test_failed_sibling_refetch_still_updates_others() {
  begin
  new_case
  three_members
  keep 8
  fail_call 'pr view 8 --json body'
  run sync 7
  check "exit 1" rc_is 1
  check "names #8 only" err_has "pr-checklist: failed to update: #8"
  check "the others reported" out_is $'pr-checklist: updated #7\npr-checklist: updated #9'
  check "#9 updated" body_lacks 9 "STALE VISIBLE LINE"
  check "#8 not edited" untouched 8
  finish "test_failed_sibling_refetch_still_updates_others"
}

test_failed_edits_are_named_in_run_order() {
  begin
  new_case
  put_pr 5 "$(member_body 5 '["Slice 2"]')"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  put_pr 9 "$(member_body 9 '["Slice 4"]')"
  fail_call 'pr edit [59] *'
  run sync 9
  check "exit 1" rc_is 1
  check "<pr> first, then by number" err_has "pr-checklist: failed to update: #9 #5"
  check "#8 still updated" out_is "pr-checklist: updated #8"
  finish "test_failed_edits_are_named_in_run_order"
}

test_broken_sibling_is_skipped() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]' | grep -Fxv -- "$END")"
  put_pr 9 "$(member_body 9 '["Slice 4"]')"
  keep 8
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #8: broken markers"
  check "#8 not edited" untouched 8
  check "#8 has no stdout line" out_is $'pr-checklist: updated #7\npr-checklist: updated #9'
  check "its record still counts" has_line 7 "- [ ] Slice 3: Download button · #8 in review"
  check "#9 updated" has_line 9 "- [ ] Slice 4: Email delivery · **this PR**"
  finish "test_broken_sibling_is_skipped"
}

test_oversized_sibling_is_skipped() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  put_pr 9 "$(member_body 9 '["Slice 4"]')"
  edit_body 8 '. + ("x" * (65536 - length))'
  keep 8
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "warning" err_has "pr-checklist: skipped #8: body over 65536 characters"
  check "#8 not edited" untouched 8
  check "#9 updated" out_has "pr-checklist: updated #9"
  finish "test_oversized_sibling_is_skipped"
}

test_sibling_coverage_is_read_from_the_fresh_body() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  # Another run re-records #8, and someone adds a line, after discovery.
  printf '%s\n\nedited by hand meanwhile\n' "$(member_body 8 '["Slice 4"]')" \
    > "$FAKE_GH_STATE/next-body-8"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "the newer coverage is kept" record_jq 8 '[.covers[].id] == ["Slice 4"]'
  check "and shown" has_line 8 "- [ ] Slice 4: Email delivery · **this PR**"
  check "the hand edit survives" has_line 8 "edited by hand meanwhile"
  finish "test_sibling_coverage_is_read_from_the_fresh_body"
}

# sync_while_sibling_changes <body>: #7 is synced while someone else replaces #8's
# body between discovery and its edit. #8 must stay as they left it.
sync_while_sibling_changes() {
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  printf '%s' "$1" > "$FAKE_GH_STATE/next-body-8"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "#8 was read again" called "pr view 8 --json body"
  check "no pr edit 8" no_call '^pr edit 8 '
  check "reported unchanged" out_has "pr-checklist: unchanged #8"
  check "body as the hand edit left it" body_is 8 "$1"
}

test_sibling_moved_to_another_initiative_is_not_edited() {
  begin
  new_case
  sync_while_sibling_changes "$(member_body 8 '["Slice 3"]' "$SLICES" "$OLD_AT" '[]' \
    'docs/projects/other/tasks.md')"
  finish "test_sibling_moved_to_another_initiative_is_not_edited"
}

test_sibling_with_removed_block_is_not_edited() {
  begin
  new_case
  sync_while_sibling_changes $'## Summary\n\nI took the checklist out.\n'
  finish "test_sibling_with_removed_block_is_not_edited"
}

test_sibling_fresh_coverage_missing_from_list_is_kept() {
  begin
  new_case
  local more
  more="$(jq -c '. + [{id: "Slice 5", title: "Audit log"},
    {id: "Slice 6", title: "Retry queue"}]' <<<"$SLICES")"
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  # Another run records two tasks this run's list has never seen.
  printf '%s' "$(member_body 8 '["Slice 5"]' "$more" "$OLD_AT" '["Slice 6"]')" \
    > "$FAKE_GH_STATE/next-body-8"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #8" out_has "pr-checklist: updated #8"
  check "covered entry kept" record_jq 8 '.covers == [{id: "Slice 5", title: "Audit log"}]'
  check "partial entry kept" record_jq 8 '.partial == [{id: "Slice 6", title: "Retry queue"}]'
  check "covered entry listed" has_line 8 "- [ ] Slice 5: Audit log · **this PR**"
  check "partial entry listed" has_line 8 "- [ ] Slice 6: Retry queue · **this PR (part)**"
  finish "test_sibling_fresh_coverage_missing_from_list_is_kept"
}

edits_are() { [ "$(grep -c '^pr edit ' "$FAKE_GH_STATE/calls.log")" -eq "$1" ]; }

test_sync_new_pr_without_siblings_reads_and_writes_once() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "one body read" called_times "pr view 7 --json body" 1
  check "one edit" edits_are 1
  check "one updated line" out_is "pr-checklist: updated #7"
  finish "test_sync_new_pr_without_siblings_reads_and_writes_once"
}

test_sync_broken_new_pr_with_failed_list_still_warns() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n\n'"$START"$'\nhalf a section\n'
  put_pr 7 "$orig"
  record "$INIT" "$SLICES" '["Slice 2"]'
  fail_call 'pr list *'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "warning" err_has "pr-checklist: skipped #7: broken markers"
  check "no pr edit" not_edited
  check "body unchanged" body_is 7 "$orig"
  finish "test_sync_broken_new_pr_with_failed_list_still_warns"
}

test_new_pr_stores_record_before_discovery() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n'
  put_pr 7 "$orig"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  keep 8
  record "$INIT" "$SLICES" '["Slice 2"]'
  fail_call 'pr list *'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "#7 carries its section" appended_after 7 "$orig"
  check "with its coverage" record_jq 7 '[.covers[].id] == ["Slice 2"]'
  check "reported once" out_is "pr-checklist: updated #7"
  check "written before any pr list" edited_before_listing 7
  check "#8 not edited" untouched 8
  finish "test_new_pr_stores_record_before_discovery"
}

test_merged_new_pr_with_unknown_base_reports_early_write() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n'
  put_pr 7 "$orig" MERGED main branch-7 false me "$MERGED_AT"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  keep 8
  no_origin_head
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "early write reported" out_is "pr-checklist: updated #7"
  check "names base_branch" err_contains "base_branch"
  check "#7 carries its section" appended_after 7 "$orig"
  check "#8 not edited" untouched 8
  finish "test_merged_new_pr_with_unknown_base_reports_early_write"
}

test_failed_early_write_exits_1() {
  begin
  new_case
  local orig=$'## Summary\n\nx\n'
  put_pr 7 "$orig"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  keep 8
  record "$INIT" "$SLICES" '["Slice 2"]'
  fail_call 'pr edit 7 *'
  run sync 7 "$REC"
  check "exit 1" rc_is 1
  check "names #7" err_has "pr-checklist: failed to update: #7"
  check "no pr list" no_call '^pr list '
  check "body unchanged" body_is 7 "$orig"
  check "#8 not edited" untouched 8
  finish "test_failed_early_write_exits_1"
}

test_failed_list_leaves_siblings_untouched() {
  begin
  local call
  # The search and the recent list, each failing alone.
  for call in '*--search*' 'pr list --state all --limit 30 *'; do
    new_case
    put_pr 7 "$(member_body 7 '["Slice 2"]')"
    put_pr 8 "$(member_body 8 '["Slice 3"]')"
    keep 7 8
    fail_call "$call"
    run sync 7
    check "[$call] exit 1" rc_is 1
    check "[$call] no pr edit" not_edited
    check "[$call] #7 unchanged" untouched 7
    check "[$call] #8 unchanged" untouched 8
  done
  finish "test_failed_list_leaves_siblings_untouched"
}

test_failed_login_lookup_exits_1() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  put_pr 9 "$(member_body 9 '["Slice 4"]')" OPEN main their-branch true stranger
  keep 7 8 9
  fail_call 'api user *'
  run sync 7
  check "exit 1" rc_is 1
  check "no pr edit" not_edited
  check "#8 unchanged" untouched 8
  check "#9 unchanged" untouched 9
  finish "test_failed_login_lookup_exits_1"
}

test_unaffected_sibling_is_not_refetched() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  local args
  for args in "" "$REC"; do
    clear_calls
    run sync 7 ${args:+"$args"}
    check "[file: ${args:+yes}] exit 0" rc_is 0
    check "[file: ${args:+yes}] #8 was considered" out_has "pr-checklist: unchanged #8"
    check "[file: ${args:+yes}] no body fetch" no_call '^pr view [0-9]* --json body$'
    check "[file: ${args:+yes}] no pr edit" not_edited
  done
  finish "test_unaffected_sibling_is_not_refetched"
}

test_second_run_is_unchanged() {
  begin
  new_case
  three_members
  run sync 7
  check "first run exit 0" rc_is 0
  check "first run wrote all three" out_is \
    $'pr-checklist: updated #7\npr-checklist: updated #8\npr-checklist: updated #9'
  keep 7 8 9
  clear_calls
  run sync 7
  check "exit 0" rc_is 0
  check "unchanged once each" out_is \
    $'pr-checklist: unchanged #7\npr-checklist: unchanged #8\npr-checklist: unchanged #9'
  check "no pr edit" not_edited
  finish "test_second_run_is_unchanged"
}

test_repeat_file_run_with_appended_task_is_unchanged() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 9"]' '[{"id":"Slice 9","title":"Retry queue"}]')"
  record "$INIT" "$SLICES" '["Slice 2"]'
  run sync 7 "$REC"
  check "first run exit 0" rc_is 0
  check "task appended" has_line 7 "- [ ] Slice 9: Retry queue · #8 in review"
  check "old time planted on #7" backdate 7
  check "old time planted on #8" backdate 8
  keep 7 8
  clear_calls
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "only unchanged" out_is $'pr-checklist: unchanged #7\npr-checklist: unchanged #8'
  check "no pr edit" not_edited
  check "#7 keeps its time" untouched 7
  check "#8 keeps its time" untouched 8
  finish "test_repeat_file_run_with_appended_task_is_unchanged"
}

test_renumbered_task_follows_title() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 2"]' \
    '[{"id":"Slice 1","title":"CSV writer"},{"id":"Slice 2","title":"Download button"}]')"
  record "$INIT" "$SLICES" '["Slice 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "linked on the new number" has_line 7 "- [ ] Slice 3: Download button · #8 in review"
  check "not on the old number" has_line 7 "- [ ] Slice 2: Export endpoint"
  check "nothing appended" record_jq 7 '(.tasks | length) == 4'
  check "#8 record says Slice 3" record_jq 8 \
    '.covers == [{id: "Slice 3", title: "Download button"}]'
  check "#8 marks Slice 3" has_line 8 "- [ ] Slice 3: Download button · **this PR**"
  finish "test_renumbered_task_follows_title"
}

test_reworded_title_keeps_file_id() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["T2"]' \
    '[{"id":"T1","title":"Read the file"},{"id":"T2","title":"Import rows"}]')"
  record "$INIT" \
    '[{"id":"T1","title":"Read the file"},{"id":"T2","title":"Import rows in batches"}]' '["T1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "link stays on T2" has_line 7 "- [ ] T2: Import rows in batches · #8 in review"
  check "nothing appended" record_jq 7 '[.tasks[].id] == ["T1", "T2"]'
  check "#8 stores the new title" record_jq 8 \
    '.covers == [{id: "T2", title: "Import rows in batches"}]'
  finish "test_reworded_title_keeps_file_id"
}

test_duplicate_titles_match_by_id() {
  begin
  new_case
  local tasks='[{"id":"T1","title":"Schema"},{"id":"T2","title":"Docs"},
    {"id":"T3","title":"API"},{"id":"T4","title":"Docs"}]'
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["T4"]' "$tasks")"
  record "$INIT" "$tasks" '["T1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "linked on T4" has_line 7 "- [ ] T4: Docs · #8 in review"
  check "not on T2" has_line 7 "- [ ] T2: Docs"
  check "#8 stays on T4" record_jq 8 '.covers == [{id: "T4", title: "Docs"}]'
  finish "test_duplicate_titles_match_by_id"
}

test_removed_covered_task_is_appended() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  # Stored as done: an appended task must still start unticked.
  put_pr 8 "$(member_body 8 '["Slice 4"]' "$(jq -c '.[3].done = true' <<<"$SLICES")")"
  put_pr 9 "$(member_body 9 '["Slice 5"]' '[{"id":"Slice 5","title":"Audit log"}]')"
  record "$INIT" "$(jq -c '.[:3]' <<<"$SLICES")" '["Slice 2"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "appended in PR number order" visible_is 7 '## Tasks

**Slice 2/5 · csv-export** (0 of 5 done)

- [ ] Slice 1: CSV writer
- [ ] Slice 2: Export endpoint · **this PR**
- [ ] Slice 3: Download button
- [ ] Slice 4: Email delivery · #8 in review
- [ ] Slice 5: Audit log · #9 in review'
  check "stored with the list" record_jq 7 \
    '.tasks[3:] == [{id: "Slice 4", title: "Email delivery", done: false},
                    {id: "Slice 5", title: "Audit log", done: false}]'
  finish "test_removed_covered_task_is_appended"
}

test_reused_slice_id_is_not_ticked() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  # Merged, so a match on the number alone would tick Bar.
  put_pr 8 "$(member_body 8 '["Slice 2"]' \
    '[{"id":"Slice 1","title":"CSV writer"},{"id":"Slice 2","title":"Foo"}]')" \
    MERGED main branch-8 false me "$MERGED_AT"
  record "$INIT" '[{"id":"Slice 1","title":"CSV writer"},{"id":"Slice 2","title":"Bar"}]' '["Slice 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "Bar unticked and unlinked" has_line 7 "- [ ] Slice 2: Bar"
  check "Foo appended under its title, ticked" has_line 7 "- [x] Foo · #8"
  check "unique IDs" record_jq 7 '[.tasks[].id] == ["Slice 1", "Slice 2", "Foo"]'
  check "#8 record follows" record_jq 8 '.covers == [{id: "Foo", title: "Foo"}]'

  local tasks
  tasks="$(jq -r .body "$FAKE_GH_STATE/prs/7.json" | grep '^<!-- castor-tasks {' \
    | sed -e 's/^<!-- castor-tasks //' -e 's/ -->$//' | jq -c .tasks)"
  record "$INIT" "${tasks:-[]}" '["Slice 1"]'
  run sync 7 "$REC"
  check "a record built from that list: exit 0" rc_is 0
  finish "test_reused_slice_id_is_not_ticked"
}

test_readded_task_with_taken_title_id_gets_suffix() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  put_pr 8 "$(member_body 8 '["Slice 2"]' \
    '[{"id":"Slice 1","title":"CSV writer"},{"id":"Slice 2","title":"Foo"}]')"
  # "Slice 2" now means other work, and another task already has the ID "Foo".
  record "$INIT" '[{"id":"Slice 1","title":"CSV writer"},{"id":"Slice 2","title":"Bar"},
    {"id":"Foo","title":"Config loader"}]' '["Slice 1"]'
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "suffixed ID" record_jq 7 '[.tasks[].id] == ["Slice 1", "Slice 2", "Foo", "Foo (2)"]'
  check "re-added line" has_line 7 "- [ ] Foo (2): Foo · #8 in review"
  check "holder of the ID unlinked" has_line 7 "- [ ] Foo: Config loader"
  check "#8 record follows" record_jq 8 '.covers == [{id: "Foo (2)", title: "Foo"}]'

  local tasks
  tasks="$(jq -r .body "$FAKE_GH_STATE/prs/7.json" | grep '^<!-- castor-tasks {' \
    | sed -e 's/^<!-- castor-tasks //' -e 's/ -->$//' | jq -c .tasks)"
  record "$INIT" "${tasks:-[]}" '["Slice 1"]'
  run sync 7 "$REC"
  check "a record built from that list: exit 0" rc_is 0
  finish "test_readded_task_with_taken_title_id_gets_suffix"
}

test_closed_synced_pr_is_left_out_of_sibling_links() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')" CLOSED
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  run sync 7
  check "exit 0" rc_is 0
  check "#8 rewritten" out_has "pr-checklist: updated #8"
  check "#7's task has no link" has_line 8 "- [ ] Slice 2: Export endpoint"
  check "no #7 on #8" body_lacks 8 "#7"
  finish "test_closed_synced_pr_is_left_out_of_sibling_links"
}

test_record_without_coverage_keeps_stored() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]' "$SLICES" "$OLD_AT" '["Slice 3"]')"
  record_without_coverage "$INIT" \
    "$(jq -c '. + [{id: "Slice 5", title: "Audit log"}]' <<<"$SLICES")"
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "stdout updated #7" out_has "pr-checklist: updated #7"
  check "coverage kept" record_jq 7 '
    .covers == [{id: "Slice 2", title: "Export endpoint"}]
    and .partial == [{id: "Slice 3", title: "Download button"}]'
  check "list replaced" record_jq 7 '(.tasks | length) == 5 and .at > $old' --arg old "$OLD_AT"
  check "covered mark" has_line 7 "- [ ] Slice 2: Export endpoint · **this PR**"
  check "partial mark" has_line 7 "- [ ] Slice 3: Download button · **this PR (part)**"
  check "new task shown" has_line 7 "- [ ] Slice 5: Audit log"
  finish "test_record_without_coverage_keeps_stored"
}

test_own_fork_record_without_coverage_keeps_stored() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')" OPEN main my-branch true me
  record_without_coverage "$INIT" "$SLICES"
  run sync 7 "$REC"
  check "exit 0" rc_is 0
  check "coverage kept" record_jq 7 '[.covers[].id] == ["Slice 2"]'
  check "covered mark" has_line 7 "- [ ] Slice 2: Export endpoint · **this PR**"
  finish "test_own_fork_record_without_coverage_keeps_stored"
}

test_record_with_one_coverage_key_replaces_stored() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]' "$SLICES" "$OLD_AT" '["Slice 3"]')"
  jq -n --arg initiative "$INIT" --argjson tasks "$SLICES" \
    '{initiative: $initiative, tasks: $tasks, covers: ["Slice 4"]}' > "$CASE/record.json"
  run sync 7 "$CASE/record.json"
  check "exit 0" rc_is 0
  check "stored coverage replaced" record_jq 7 '[.covers[].id] == ["Slice 4"] and .partial == []'

  # One key present and empty is not "omitted": nothing is covered.
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')"
  keep 7
  jq -n --arg initiative "$INIT" --argjson tasks "$SLICES" \
    '{initiative: $initiative, tasks: $tasks, covers: []}' > "$CASE/record.json"
  run sync 7 "$CASE/record.json"
  check "empty covers alone: exit 2 (got $RC)" rc_is 2
  check "empty covers alone: not edited" untouched 7
  finish "test_record_with_one_coverage_key_replaces_stored"
}

# refused <label>: a coverage-less record for #7 must exit 2 and edit nothing.
refused() {
  put_pr 8 "$(member_body 8 '["Slice 3"]')"
  keep 7 8
  record_without_coverage "$INIT" "$SLICES"
  run sync 7 "$REC"
  check "$1: exit 2 (got $RC)" rc_is 2
  check "$1: no pr edit" not_edited
  check "$1: #7 unchanged" untouched 7
}

test_record_without_coverage_and_no_record_exits_2() {
  begin
  new_case
  put_pr 7 $'## Summary\n\nx\n'
  refused "plain body"
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]' "$SLICES" "$OLD_AT" '[]' 'docs/projects/other/tasks.md')"
  refused "another initiative's record"
  finish "test_record_without_coverage_and_no_record_exits_2"
}

test_untrusted_fork_record_without_coverage_exits_2() {
  begin
  new_case
  put_pr 7 "$(member_body 7 '["Slice 2"]')" OPEN main their-branch true stranger
  refused "fork by another author"
  finish "test_untrusted_fork_record_without_coverage_exits_2"
}

test_commented_heading_is_not_a_boundary() {
  begin
  local comment head tail=$'## Problem\n\nIt broke.\n'
  for comment in $'<!--\n## Notes\n-->' $'<!-- template\n\n## Notes\n\nend -->' \
    $'<!--\n## Notes\n-->\n\n<!-- a one-line note -->'; do
    new_case
    head=$'## Summary\n\nx\n\n'"$comment"$'\n\n'
    put_pr 7 "$head$tail"
    record "$INIT" "$SLICES" '["Slice 2"]'
    run sync 7 "$REC"
    check "[$comment] exit 0" rc_is 0
    check "[$comment] section after the comment, before Problem" inserted_between 7 "$head" "$tail"
  done
  finish "test_commented_heading_is_not_a_boundary"
}

test_code_span_or_unclosed_comment_hides_no_heading() {
  begin
  local text head
  # The "-->" below Problem would close a comment, had one been opened.
  local tail=$'## Problem\n\nIt maps a --> b.\n'
  for text in 'Strips `<!--` from titles.' 'Strips `` <!-- `` from titles.' \
    $'<!-- never closed'; do
    new_case
    head=$'## Summary\n\n'"$text"$'\n\n'
    # An unclosed comment has no "-->" anywhere after it.
    [ "$text" != '<!-- never closed' ] || tail=$'## Problem\n\nIt broke.\n'
    put_pr 7 "$head$tail"
    record "$INIT" "$SLICES" '["Slice 2"]'
    run sync 7 "$REC"
    check "[$text] exit 0" rc_is 0
    check "[$text] section before Problem" inserted_between 7 "$head" "$tail"
  done
  finish "test_code_span_or_unclosed_comment_hides_no_heading"
}

# --- demo -----------------------------------------------------------------------
# Two PRs of one initiative, synced against the fake gh, for a human to read:
# both open, then #101 merged into main and #102 synced again.
demo_sync() { # <n> [record.json]
  run sync "$@"
  printf '$ pr-checklist sync %s%s   (exit %s)\n%s\n' "$1" "${2:+ record.json}" "$RC" "$OUT"
  [ -z "$ERR" ] || printf '%s\n' "$ERR"
  [ "$RC" -eq 0 ]
}

demo_bodies() {
  local n
  for n in 101 102; do
    printf '\n===== body of #%s =====\n' "$n"
    jq -r .body "$FAKE_GH_STATE/prs/$n.json"
  done
}

demo() {
  local n slice
  begin
  new_case
  put_pr 101 $'## Summary\n\nAdds the CSV export endpoint.\n\n## Testing\n\nUnit tests.\n'
  put_pr 102 $'## Summary\n\nAdds the download button.\n\n## Testing\n\nUnit tests.\n'
  for n in 101 102; do
    slice="Slice 2"
    [ "$n" -eq 101 ] || slice="Slice 3"
    record "$INIT" "$(jq -c '.[0].done = true' <<<"$SLICES")" "[\"$slice\"]"
    demo_sync "$n" "$REC" || return 1
  done
  demo_bodies
  printf '\n##### #101 merged into main #####\n\n'
  mark_merged 101 "$MERGED_AT" || return 1
  demo_sync 102 || return 1
  demo_bodies
  for n in 101 102; do
    line_matches "$n" '^- \[x\] Slice 2: Export endpoint · ' >/dev/null || {
      echo "demo: #$n does not show the merged PR's task ticked" >&2
      return 1
    }
  done
  [ ! -s "$FAKE_GH_REJECTED" ] || { echo "demo: gh calls outside the contract" >&2; return 1; }
}

if [ "${1:-}" = demo ]; then
  demo
  exit
fi

echo "pr-checklist"

# No early exit when the script is missing: every case then shows it can fail.
if [ -x "$PR_CHECKLIST" ]; then
  pass "shared/pr-checklist exists and is executable"
else
  fail "shared/pr-checklist exists and is executable"
fi

test_sync_inserts_section_after_summary
test_sync_subheading_in_summary_stays_above_section
test_sync_appends_without_summary
test_sync_summary_is_last_heading_appends
test_sync_empty_body_gets_section
test_sync_replaces_existing_section_only
test_sync_without_file_reuses_record_and_is_unchanged
test_sync_without_record_reports_no_checklist
test_fenced_markers_are_left_alone
test_crlf_body_replaces_section
test_broken_markers_skip_with_warning
test_sync_two_starts_before_end_skips_with_warning
test_sync_unclosed_fence_adds_one_section
test_body_over_limit_skips
test_sync_body_at_limit_is_written_and_one_over_is_skipped
test_done_flag_ticks_task
test_partial_marks_part_and_stays_unticked
test_task_file_name_and_ids
test_plan_file_name_drops_date_and_extension
test_item_without_id_shows_title_only
test_title_mention_and_closing_keyword_are_neutralised
test_title_newline_and_comment_opener_are_flattened
test_record_round_trips_hostile_title
test_sync_view_failure_exits_1
test_sync_body_refetch_failure_exits_1
test_sync_rewrites_the_freshly_fetched_body
test_sync_edit_failure_exits_1
test_tag_lists_several_slices
test_second_run_with_same_file_does_not_edit
test_sync_changed_tasks_take_a_new_time
test_fork_pr_record_without_file_is_skipped
test_sync_own_fork_pr_record_without_file_is_trusted
test_sync_user_lookup_failure_exits_1
test_invalid_record_exits_2
test_sync_bad_arguments_exits_2
test_open_siblings_link_each_other
test_links_are_in_pr_number_order
test_merged_sibling_ticks_task
test_merged_partial_does_not_tick
test_child_merged_into_open_parent_waits
test_child_ticks_after_parent_lands
test_parent_chain_of_two_lands
test_parent_already_held_needs_no_lookup
test_old_parent_merged_before_child_does_not_count
test_fork_parent_does_not_count
test_back_and_forth_merges_finish_quickly
test_merged_into_configured_base_ticks_task
test_parent_lookups_stop_at_10_levels
test_failed_parent_lookup_leaves_siblings_untouched
test_unknown_base_exits_1
test_merged_new_pr_with_unknown_base_reports_early_write
test_removed_merged_task_is_ticked
test_closed_pr_is_ignored
test_fork_pr_is_ignored_unless_own
test_user_lookup_happens_once_with_two_fork_siblings
test_untrusted_pr_without_file_edits_no_sibling
test_newest_list_wins
test_new_pr_with_same_list_keeps_stored_time
test_recent_list_covers_search_lag
test_search_finds_sibling_older_than_recent_list
test_mention_without_record_is_ignored
test_different_initiative_is_not_edited
test_open_stacked_child_is_in_review
test_one_failed_edit_still_updates_others
test_failed_sibling_refetch_still_updates_others
test_failed_edits_are_named_in_run_order
test_broken_sibling_is_skipped
test_oversized_sibling_is_skipped
test_sibling_coverage_is_read_from_the_fresh_body
test_sibling_moved_to_another_initiative_is_not_edited
test_sibling_with_removed_block_is_not_edited
test_sibling_fresh_coverage_missing_from_list_is_kept
test_sync_new_pr_without_siblings_reads_and_writes_once
test_sync_broken_new_pr_with_failed_list_still_warns
test_new_pr_stores_record_before_discovery
test_failed_early_write_exits_1
test_failed_list_leaves_siblings_untouched
test_failed_login_lookup_exits_1
test_unaffected_sibling_is_not_refetched
test_second_run_is_unchanged
test_repeat_file_run_with_appended_task_is_unchanged
test_renumbered_task_follows_title
test_reworded_title_keeps_file_id
test_duplicate_titles_match_by_id
test_removed_covered_task_is_appended
test_reused_slice_id_is_not_ticked
test_readded_task_with_taken_title_id_gets_suffix
test_closed_synced_pr_is_left_out_of_sibling_links
test_record_without_coverage_keeps_stored
test_own_fork_record_without_coverage_keeps_stored
test_record_with_one_coverage_key_replaces_stored
test_record_without_coverage_and_no_record_exits_2
test_untrusted_fork_record_without_coverage_exits_2
test_commented_heading_is_not_a_boundary
test_code_span_or_unclosed_comment_hides_no_heading

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
