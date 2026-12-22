#!/usr/bin/env bash
# Tests for docs/contract.md `## Finding` and `## Rule id`. The jq validator below is
# the contract in executable form: the `## Finding` keys, severity set, the agent pattern,
# line >= 1, end_line >= line, and the rule-id regex (both with no newline). The fixtures
# hold good and bad findings; no network.
# A reconcile step can break the validator in a temp copy of this script to prove
# the cases can fail.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FIX_DIR="$SCRIPT_DIR/fixtures/contract"
GOOD="$FIX_DIR/findings-good.json"
BAD="$FIX_DIR/findings-bad.json"

PASSES=0
FAILURES=0
pass() { echo "  [PASS] $1"; PASSES=$((PASSES + 1)); }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

# The docs/contract.md `## Rule id` regex, verbatim; a case below checks docs/contract.md holds the same string.
RULE_RE='^(lld\.[a-z0-9-]+|guideline:[^#[:space:]]+#[a-z0-9-]+|new:[a-z0-9-]+|[a-z][a-z0-9-]*(:[A-Za-z0-9]+)?)$'
CONTRACT="$SCRIPT_DIR/../../docs/contract.md"

# The docs/contract.md `## Finding` agent pattern (the agent field and the agent part of a
# contributors entry), verbatim; cases below check VALIDATOR, docs/contract.md and
# skills/pr-review/SKILL.md each hold the same string.
AGENT_RE='^[a-z][a-z0-9-]*$'

# The validator takes one finding object and yields true or false.
# docs/contract.md `## Finding`: agent, severity, file, line, section, rule, found, why, fix, with
# end_line and contributors optional. agent matches the agent pattern and contains no
# newline (an absent agent is invalid); rule is a non-empty string matching the rule-id
# regex with no newline (jq's $ matches before a final newline, so the regex alone
# accepts "x-y" plus a newline, and a newline breaks the marker parse). line is an
# integer >= 1; end_line, when present, is an integer >= line; the rest are non-empty
# strings. contributors is an array of at least 2 "<agent>:<rule>"
# strings, all distinct: split on the FIRST ":", the agent part matches the agent
# pattern, the rest matches the rule-id regex. No entry contains ",", "<", ">" or a
# newline (the marker is a comma-joined list inside an HTML comment).
VALIDATOR='
def nes: type == "string" and length > 0;
def int: type == "number" and . == floor;
def rule_ok: nes and (test("\n") | not) and test($re);
def agent_ok: nes and (test("\n") | not) and test("^[a-z][a-z0-9-]*$");
def contributor_ok:
  type == "string"
  and (test("[,<>\n]") | not)
  and (index(":") as $i
    | $i != null
    and (.[:$i] | agent_ok)
    and (.[$i + 1:] | rule_ok));
type == "object"
and (.agent | agent_ok)
and (.severity | . == "BLOCKER" or . == "WARNING" or . == "SUGGESTION")
and (.file | nes)
and (.line | int and . >= 1)
and (.line as $l | (has("end_line") | not) or (.end_line | int and . >= $l))
and (.section | nes)
and (.rule | rule_ok)
and (.found | nes)
and (.why | nes)
and (.fix | nes)
and ((has("contributors") | not)
  or (.contributors | type == "array" and length >= 2 and (unique | length) == length and all(.[]; contributor_ok)))
'

# is_valid <json>: succeeds when the single finding passes the validator.
is_valid() { [ "$(printf '%s' "$1" | jq -r --arg re "$RULE_RE" "$VALIDATOR" 2>/dev/null)" = "true" ]; }

# BASE is a valid finding; cases mutate one field with a jq filter.
BASE='{"agent":"a","severity":"WARNING","file":"f.txt","line":3,"section":"s","rule":"x-y","found":"f","why":"w","fix":"x"}'

# expect_valid / expect_invalid <label> <jq filter applied to BASE>
expect_valid() {
  if is_valid "$(printf '%s' "$BASE" | jq -c "$2")"; then pass "$1"; else fail "$1"; fi
}
expect_invalid() {
  if is_valid "$(printf '%s' "$BASE" | jq -c "$2")"; then fail "$1"; else pass "$1"; fi
}

echo "castor contract (docs/contract.md ## Finding)"

if ! command -v jq >/dev/null 2>&1; then
  fail "jq is installed"
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  exit 1
fi

# --- the pr-review filter, executed --------------------------------------------
# The jq program in skills/pr-review/SKILL.md decides what gets posted and what the
# marker carries, so these cases run it, not a copy. PR_REVIEW_SKILL may be set in
# the environment to point at another SKILL.md; a reconcile step uses it to prove
# the cases can fail against a mutated copy.
# Two steps and a sanity check before the trap: a failed mktemp must never
# leave the EXIT trap pointing at the repo root.
RAW_TMP="$(mktemp -d)" || { echo "mktemp -d failed" >&2; exit 1; }
[ -n "$RAW_TMP" ] && [ -d "$RAW_TMP" ] || { echo "bad temp root" >&2; exit 1; }
TMP="$(cd "$RAW_TMP" && pwd -P)"
case "$TMP" in "" | "/") echo "unsafe temp root" >&2; exit 1 ;; esac
trap 'rm -rf "$TMP"' EXIT

FILTER_SKILL="${PR_REVIEW_SKILL:-$SCRIPT_DIR/../../skills/pr-review/SKILL.md}"
FILTER_PROG="$TMP/prog.jq"
awk '/^```jq$/{f=1;next} /^```$/{f=0} f' "$FILTER_SKILL" > "$FILTER_PROG" 2>/dev/null
FILTER_OK=1
if [ ! -s "$FILTER_PROG" ] || ! grep -q '[^[:space:]]' "$FILTER_PROG"; then
  FILTER_OK=0
  fail "the fenced jq block in $FILTER_SKILL extracts to a non-empty program (every filter case is skipped)"
fi

# run_filter <findings json array>: runs the extracted program on the array and
# sets FOUT (stdout), FERR (stderr) and FRC (exit status).
run_filter() {
  printf '%s' "$1" > "$TMP/findings.json"
  FOUT="$(jq -c --arg re "$RULE_RE" -f "$FILTER_PROG" "$TMP/findings.json" 2>"$TMP/stderr")"
  FRC=$?
  FERR="$(cat "$TMP/stderr")"
}

# fexp <label> <findings json array> <expected output json>: the filter exits 0
# and prints exactly the expected object (key order does not matter).
fexp() {
  [ "$FILTER_OK" -eq 1 ] || return 0
  run_filter "$2"
  if [ "$FRC" -eq 0 ] && printf '%s' "$FOUT" | jq -e --argjson exp "$3" '. == $exp' >/dev/null 2>&1; then
    pass "$1"
  else
    fail "$1 (rc=$FRC, got: ${FOUT:-nothing})"
  fi
}

# out_json <kept findings json array> <dropped> <lost_contributors> <lost_end_line>
out_json() {
  jq -cn --argjson k "$1" --argjson d "$2" --argjson c "$3" --argjson e "$4" \
    '{kept: $k, dropped: $d, lost_contributors: $c, lost_end_line: $e}'
}

# --- fixtures are arrays of the promised size ---------------------------------
for pair in "$GOOD:3" "$BAD:4"; do
  f="${pair%:*}"
  want="${pair#*:}"
  name="$(basename "$f")"
  if [ ! -f "$f" ]; then
    fail "fixtures/contract/$name exists"
    continue
  fi
  got="$(jq 'if type == "array" then length else -1 end' "$f" 2>/dev/null || echo -1)"
  if [ "$got" = "$want" ]; then
    pass "fixtures/contract/$name is an array of $want findings"
  else
    fail "fixtures/contract/$name is an array of $want findings (got $got)"
  fi
done

# --- each good finding passes -------------------------------------------------
if [ -f "$GOOD" ]; then
  i=0
  while [ "$i" -lt 3 ]; do
    v="$(jq -r --arg re "$RULE_RE" ".[$i] | $VALIDATOR" "$GOOD" 2>/dev/null)"
    if [ "$v" = "true" ]; then
      pass "good finding $i passes the validator"
    else
      fail "good finding $i passes the validator (got: ${v:-no verdict})"
    fi
    i=$((i + 1))
  done
fi

# --- each bad finding fails; the label names its defect -----------------------
if [ -f "$BAD" ]; then
  i=0
  for label in "empty why" "severity INFO" "rule Foo.Bar" "missing file"; do
    v="$(jq -r --arg re "$RULE_RE" ".[$i] | $VALIDATOR" "$BAD" 2>/dev/null)"
    if [ "$v" = "false" ]; then
      pass "bad finding $i ($label) fails the validator"
    else
      fail "bad finding $i ($label) fails the validator (got: ${v:-no verdict})"
    fi
    i=$((i + 1))
  done
fi

# --- boundaries of docs/contract.md `## Finding` beyond the fixtures -------------------------------------
expect_valid "a finding without end_line passes" '.'
expect_valid "an integer end_line passes" '. + {end_line: 5}'
expect_invalid "a string end_line fails" '. + {end_line: "5"}'
expect_invalid "a string line fails" '.line = "3"'
expect_invalid "a fractional line fails" '.line = 3.5'
expect_valid "severity BLOCKER passes" '.severity = "BLOCKER"'
expect_valid "severity WARNING passes" '.severity = "WARNING"'
expect_valid "severity SUGGESTION passes" '.severity = "SUGGESTION"'
expect_invalid "lower-case severity fails" '.severity = "warning"'

# Rule ids: accepted and rejected forms for each alternative of the `## Rule id` regex.
expect_valid "rule id lld.tree-owner passes" '.rule = "lld.tree-owner"'
expect_valid "rule id guideline:docs/g.md#no-catch passes" '.rule = "guideline:docs/g.md#no-catch"'
expect_valid "rule id new:thing-x passes" '.rule = "new:thing-x"'
expect_valid "rule id plain-id passes" '.rule = "plain-id"'
expect_valid "rule id tool:SC2086 passes" '.rule = "tool:SC2086"'
expect_invalid "rule id Foo.Bar fails" '.rule = "Foo.Bar"'
expect_invalid "rule id lld.Tree fails" '.rule = "lld.Tree"'
expect_invalid "rule id guideline:no-anchor fails (hyphen is not allowed in the tool-code suffix)" '.rule = "guideline:no-anchor"'
expect_invalid "rule id guideline with a space fails" '.rule = "guideline:a b#c"'
expect_invalid "rule id new: with no name fails" '.rule = "new:"'
expect_invalid "rule id starting with a digit fails" '.rule = "1abc"'
expect_invalid "rule id with a hyphenated suffix fails" '.rule = "a:b-c"'
expect_invalid "empty rule id fails" '.rule = ""'

# Contributors (docs/contract.md `## Finding`): optional, an array of >= 2 distinct "<agent>:<rule>" strings,
# present only on a record merged from 2+ reviewers; no entry contains "," "<" ">" or
# a newline. Each case runs twice, through VALIDATOR and through the pr-review filter
# (which must keep the finding and strip a bad contributors, counting it in
# lost_contributors). Each invalid case has a valid twin that differs only in the
# contributors value, so a check that rejects everything fails.
# contrib_valid / contrib_invalid <label> <contributors as a JSON value>
contrib_valid() {
  expect_valid "$1" ". + {contributors: $2}"
  local f
  f="$(printf '%s' "$BASE" | jq -c --argjson c "$2" '. + {contributors: $c}')"
  fexp "filter keeps valid contributors untouched: $1" "[$f]" "$(out_json "[$f]" 0 0 0)"
}
contrib_invalid() {
  expect_invalid "$1" ". + {contributors: $2}"
  local f b
  f="$(printf '%s' "$BASE" | jq -c --argjson c "$2" '. + {contributors: $c}')"
  b="$(printf '%s' "$BASE" | jq -c .)"
  fexp "filter strips bad contributors and keeps the finding: $1" "[$f]" "$(out_json "[$b]" 0 1 0)"
}

CONTRIB_OK='["code-reviewer:new:x","comment-analyzer:new:x"]'
contrib_valid "contributors with 2 valid entries passes" "$CONTRIB_OK"
contrib_valid "contributors with 3 entries passes" '["code-reviewer:new:x","comment-analyzer:new:x","lld-reviewer:lld.tree-owner"]'
contrib_valid "contributors entries with tool-code and guideline rules pass" '["a:tool:SC2086","b:guideline:docs/g.md#no-catch"]'
contrib_valid "an agent part with digits and hyphens passes" '["a1-b2:x-y","c:x-y"]'
contrib_valid "the same agent with two different rules passes" '["a:new:x","a:new:y"]'
contrib_invalid "contributors [] fails" '[]'
contrib_invalid "contributors with 1 entry fails" '["code-reviewer:new:x"]'
contrib_invalid "contributors as a string fails" '"bad entry"'
contrib_invalid "contributors null fails" 'null'
contrib_invalid "contributors as an object fails" '{"a":"b:x-y"}'
contrib_invalid "a contributors entry with no colon fails" '["code-reviewer:new:x","badentry"]'
contrib_invalid "a contributors entry with agent part Bad fails" '["Bad:new:x","comment-analyzer:new:x"]'
contrib_invalid "a contributors entry with an empty agent part fails" '[":new:x","comment-analyzer:new:x"]'
contrib_invalid "a contributors entry whose rule part fails the rule regex fails" '["code-reviewer:Foo.Bar","comment-analyzer:new:x"]'
contrib_invalid "a contributors entry with an empty rule part fails" '["code-reviewer:","comment-analyzer:new:x"]'
contrib_invalid "a contributors entry with an agent that has a space fails" '["bad agent:new:x","comment-analyzer:new:x"]'
contrib_invalid "contributors with non-string entries fails" '[1,2]'
contrib_invalid "contributors with one non-string entry fails" '["code-reviewer:new:x",2]'
# Entries that satisfy the agent pattern and the rule regex yet would corrupt the
# marker: only the distinct and the [,<>\n] checks reject these. Twins are the valid
# cases above and the ones just below.
contrib_valid "twin: two distinct new: entries pass" '["a:new:x","b:new:x"]'
contrib_invalid "duplicate contributors entries fail" '["a:new:x","a:new:x"]'
contrib_valid "twin: a guideline entry with no separator in its path passes" '["a:guideline:de.md#x","b:new:x"]'
contrib_invalid "a contributors entry containing a comma fails" '["a:guideline:d,e.md#x","b:new:x"]'
contrib_invalid "a contributors entry containing < fails" '["a:guideline:d<e.md#x","b:new:x"]'
contrib_invalid "a contributors entry containing > fails" '["a:guideline:d>e.md#x","b:new:x"]'
contrib_invalid "a contributors entry containing --> fails" '["a:guideline:d-->e.md#x","b:new:x"]'
# jq's $ matches before a final newline, so the rule regex alone accepts this entry.
contrib_invalid "a contributors entry with a trailing newline fails" '["a:new:x\n","b:new:x"]'
# E4: a null or non-string element. Twin: the 2-entry valid cases above (e.g. CONTRIB_OK).
contrib_invalid "a contributors element null fails" '["a:new:x",null]'
contrib_invalid "a contributors element 5 fails" '["a:new:x",5]'
contrib_invalid "a contributors element {} fails" '["a:new:x",{}]'
contrib_invalid "a nested array as a contributors element fails" '["a:new:x",["a:x-y"]]'
contrib_invalid "a leading null contributors element fails" '[null,"a:new:x"]'

# --- pr-review filter: behaviour beyond contributors -----------------------------
# F <jq filter on BASE> prints one compact finding derived from BASE.
F() { printf '%s' "$BASE" | jq -c "$1"; }
B="$(F .)"

fexp "filter: absent contributors stays absent, nothing lost" "[$B]" "$(out_json "[$B]" 0 0 0)"
fexp "filter: [] gives kept [], dropped 0, nothing lost" '[]' "$(out_json '[]' 0 0 0)"
if [ "$FILTER_OK" -eq 1 ]; then
  run_filter '[]'
  if [ "$FRC" -eq 0 ]; then pass "filter: [] exits 0"; else fail "filter: [] exits 0 (rc=$FRC)"; fi
fi

# end_line: removed when not an integer >= line; the finding stays.
E_BAD="$(F '. + {end_line: 2}')"
fexp "filter: end_line below line is removed, finding kept, lost_end_line 1" "[$E_BAD]" "$(out_json "[$B]" 0 0 1)"
E_EQ="$(F '. + {end_line: 3}')"
fexp "filter: end_line equal to line is kept" "[$E_EQ]" "$(out_json "[$E_EQ]" 0 0 0)"
E_GT="$(F '. + {end_line: 9}')"
fexp "filter: end_line above line is kept" "[$E_GT]" "$(out_json "[$E_GT]" 0 0 0)"
fexp "filter: a string end_line is removed, finding kept" "[$(F '. + {end_line: "5"}')]" "$(out_json "[$B]" 0 0 1)"
fexp "filter: a fractional end_line is removed, finding kept" "[$(F '. + {end_line: 4.5}')]" "$(out_json "[$B]" 0 0 1)"
fexp "filter: a null end_line is removed, finding kept" "[$(F '. + {end_line: null}')]" "$(out_json "[$B]" 0 0 1)"
fexp "filter: bad end_line and bad contributors are both stripped and counted" \
  "[$(F '. + {end_line: 1, contributors: ["a:new:x"]}')]" "$(out_json "[$B]" 0 1 1)"

# Counts are per finding: one bad, one good.
GOOD_C="$(F '. + {contributors: ["a:new:x","b:new:x"]}')"
BAD_C="$(F '. + {contributors: ["a:new:x"]}')"
fexp "filter: lost_contributors counts only the findings that lost them" "[$GOOD_C,$BAD_C]" "$(out_json "[$GOOD_C,$B]" 0 1 0)"

# Findings the filter drops (counted in dropped, absent from kept).
fexp "filter: an empty section drops the finding" "[$(F '.section = ""')]" "$(out_json '[]' 1 0 0)"
fexp "filter: an empty why drops the finding" "[$(F '.why = ""')]" "$(out_json '[]' 1 0 0)"
fexp "filter: a missing file drops the finding" "[$(F 'del(.file)')]" "$(out_json '[]' 1 0 0)"
fexp "filter: a non-string fix drops the finding" "[$(F '.fix = 5')]" "$(out_json '[]' 1 0 0)"
fexp "filter: a rule outside the regex drops the finding" "[$(F '.rule = "Foo.Bar"')]" "$(out_json '[]' 1 0 0)"
fexp "filter: a non-string rule drops the finding" "[$(F '.rule = 5')]" "$(out_json '[]' 1 0 0)"
fexp "filter: line 0 drops the finding" "[$(F '.line = 0')]" "$(out_json '[]' 1 0 0)"
fexp "filter: a fractional line drops the finding" "[$(F '.line = 3.5')]" "$(out_json '[]' 1 0 0)"
fexp "filter: a string line drops the finding" "[$(F '.line = "3"')]" "$(out_json '[]' 1 0 0)"
fexp "filter: line 1 is kept" "[$(F '.line = 1')]" "$(out_json "[$(F '.line = 1')]" 0 0 0)"
fexp "filter: a null element is dropped, not fatal" "[null,$B]" "$(out_json "[$B]" 1 0 0)"
fexp "filter: a dropped finding's bad keys are not counted as lost" \
  "[$(F '.why = "" | . + {end_line: 1, contributors: ["a:new:x"]}'),$B]" "$(out_json "[$B]" 1 0 0)"
fexp "filter: dropped counts every dropped finding among kept ones" \
  "[$B,$(F '.why = ""'),$(F '.line = 0'),$B]" "$(out_json "[$B,$B]" 2 0 0)"

# --- E1 to E3: rule newline, agent pattern, line and end_line ranges -------------
# Each row of the plan's behaviour table runs through VALIDATOR; the rows whose
# filter behaviour is new also run through the real pr-review filter. Every invalid
# case has a valid twin that differs only in the changed field.
# edge_valid / edge_invalid <label> <jq filter applied to BASE>: VALIDATOR verdict
# plus the filter keeping the finding untouched / dropping it (dropped 1, kept []).
edge_valid() {
  expect_valid "$1" "$2"
  local f
  f="$(F "$2")"
  fexp "filter keeps: $1" "[$f]" "$(out_json "[$f]" 0 0 0)"
}
edge_invalid() {
  expect_invalid "$1" "$2"
  fexp "filter drops: $1" "[$(F "$2")]" "$(out_json '[]' 1 0 0)"
}

# E1: a rule id contains no newline (jq's $ matches before a final newline).
edge_valid "twin: rule x-y passes" '.rule = "x-y"'
edge_invalid "rule x-y followed by a newline fails" '.rule = "x-y\n"'

# E2: agent matches ^[a-z][a-z0-9-]*$ and contains no newline; an absent agent is invalid.
edge_valid "agent code-reviewer passes" '.agent = "code-reviewer"'
edge_valid "agent with digits and hyphens passes" '.agent = "a1-b2"'
edge_invalid "agent key absent fails" 'del(.agent)'
edge_invalid "agent Code-Reviewer fails" '.agent = "Code-Reviewer"'
edge_invalid "agent a,b fails" '.agent = "a,b"'
edge_invalid "agent a>b fails" '.agent = "a>b"'
edge_invalid "agent with a space fails" '.agent = "a b"'
edge_invalid "an empty agent fails" '.agent = ""'
edge_invalid "agent a followed by a newline fails" '.agent = "a\n"'
edge_invalid "a non-string agent fails" '.agent = 5'
# Shape cases: each fails for ONE reason, so a loosening of exactly that part of the
# pattern flips it. Why: the agent is the one defence between a malformed name and the
# improver's first-":" split; a name like castor:code-reviewer would be attributed to
# agent "castor" with rule "code-reviewer:x-y". The cases above all fail for another
# reason (case in the middle, "," ">" space, empty, newline, type), so none of them
# notices a pattern that merely admits ":", "_", a leading digit or a leading capital.
edge_invalid "a plugin-prefixed agent castor:code-reviewer fails" '.agent = "castor:code-reviewer"'
edge_invalid "an agent with a leading digit 1a fails" '.agent = "1a"'
edge_invalid "an agent with a leading hyphen -a fails" '.agent = "-a"'
edge_invalid "an agent with an underscore a_b fails" '.agent = "a_b"'
edge_invalid "an agent with a mid-string capital aB fails" '.agent = "aB"'
edge_invalid "an agent with a leading capital Ab fails" '.agent = "Ab"'
edge_invalid "an agent with a leading Unicode letter fails" '.agent = "éa"'
# The pattern's [a-z0-9-]* tail admits a trailing hyphen (docs/contract.md, E2), so a-
# is the valid twin that keeps a "tighten to no trailing hyphen" change from passing.
edge_valid "twin: agent with a trailing hyphen a- passes" '.agent = "a-"'

# E3: line >= 1 and end_line >= line. The filter keeps a finding whose end_line is bad
# (it removes end_line), and those filter cases exist above, so these rows check VALIDATOR
# and, for line -4, the filter drop (line 0 and line 1 have their own filter cases above).
expect_valid "line 1 passes" '.line = 1'
expect_invalid "line 0 fails" '.line = 0'
edge_invalid "line -4 fails" '.line = -4'
expect_valid "twin: end_line equal to line passes" '. + {end_line: 3}'
expect_valid "end_line above line passes" '. + {end_line: 9}'
expect_invalid "end_line below line fails" '. + {end_line: 2}'
expect_invalid "end_line 0 below line fails" '. + {end_line: 0}'
expect_invalid "end_line below a larger line fails" '.line = 10 | . + {end_line: 9}'
expect_valid "twin: end_line equal to a larger line passes" '.line = 10 | . + {end_line: 10}'

# A non-object array element aborts jq (exit 5): the skill's step 1 turns that into
# "post nothing", so the abort must stay loud: non-zero exit, a message, no output.
for bad in '[1]' '["x"]' '[[]]'; do
  if [ "$FILTER_OK" -eq 1 ]; then
    run_filter "$bad"
    if [ "$FRC" -ne 0 ] && [ -n "$FERR" ] && [ -z "$FOUT" ]; then
      pass "filter: non-object element in $bad exits non-zero with stderr and no stdout (rc=$FRC)"
    else
      fail "filter: non-object element in $bad exits non-zero with stderr and no stdout (rc=$FRC, stderr='${FERR}', stdout='${FOUT}')"
    fi
  fi
done
if [ "$FILTER_OK" -eq 1 ]; then
  run_filter "[$B,1]"
  if [ "$FRC" -ne 0 ] && [ -n "$FERR" ] && [ -z "$FOUT" ]; then
    pass "filter: a non-object after a valid finding still aborts with no partial output"
  else
    fail "filter: a non-object after a valid finding still aborts with no partial output (rc=$FRC)"
  fi
fi


# The contract and this test must not drift: the rule-id regex and the contributors
# agent pattern each appear verbatim in contract.md and pr-review's jq, and the
# agent pattern also in VALIDATOR above (that jq is the executable copy).
PR_REVIEW="$SCRIPT_DIR/../../skills/pr-review/SKILL.md"
for doc in "$CONTRACT" "$PR_REVIEW"; do
  rel="${doc#"$SCRIPT_DIR"/../../}"
  if [ -f "$doc" ] && grep -qF -- "$RULE_RE" "$doc"; then
    pass "$rel holds the validator rule-id regex verbatim"
  else
    fail "$rel holds the validator rule-id regex verbatim"
  fi
  if [ -f "$doc" ] && grep -qF -- "$AGENT_RE" "$doc"; then
    pass "$rel holds the contributors agent pattern verbatim"
  else
    fail "$rel holds the contributors agent pattern verbatim"
  fi
done
case $VALIDATOR in
  *"$AGENT_RE"*) pass "VALIDATOR holds the contributors agent pattern verbatim" ;;
  *) fail "VALIDATOR holds the contributors agent pattern verbatim" ;;
esac

# Every key is required except end_line.
for k in agent severity file line section rule found why fix; do
  expect_invalid "a finding missing '$k' fails" "del(.$k)"
done

# --- posted-comment Tail (docs/contract.md `## Tail`): fixtures/contract/comments.txt -------------------
# Two bodies split by a '---' line; each body's last two lines are the frozen Tail.
COMMENTS="$FIX_DIR/comments.txt"
TAIL_SUB='<sub>Wrong here? 👎 or reply with one line on why; reasons tune the rubric.</sub>'
if [ ! -f "$COMMENTS" ]; then
  fail "fixtures/contract/comments.txt exists"
else
  bodies="$(grep -c '^---$' "$COMMENTS"; true)"
  if [ "$bodies" = "1" ]; then
    pass "comments.txt holds two bodies separated by one --- line"
  else
    fail "comments.txt holds two bodies separated by one --- line (found $bodies separators)"
  fi
  # The frozen <sub> line must also live in the contract and the posting skill, so
  # drift in either file fails here instead of passing against this script's copy.
  for doc in "$CONTRACT" "$SCRIPT_DIR/../../skills/pr-review/SKILL.md"; do
    rel="${doc#"$SCRIPT_DIR"/../../}"
    if [ -f "$doc" ] && grep -qF -- "$TAIL_SUB" "$doc"; then
      pass "$rel holds the frozen Tail <sub> line"
    else
      fail "$rel holds the frozen Tail <sub> line"
    fi
  done
  n=0
  while [ "$n" -lt 2 ]; do
    n=$((n + 1))
    body="$(awk -v want="$n" 'BEGIN{b=1} /^---$/{b++; next} b==want{print}' "$COMMENTS")"
    sub_line="$(printf '%s\n' "$body" | tail -n 2 | head -n 1)"
    marker="$(printf '%s\n' "$body" | tail -n 1)"
    blank="$(printf '%s\n' "$body" | tail -n 3 | head -n 1)"
    if [ -z "$blank" ]; then
      pass "comment $n: a blank line precedes the Tail"
    else
      fail "comment $n: a blank line precedes the Tail"
    fi
    if [ "$sub_line" = "$TAIL_SUB" ]; then
      pass "comment $n: second-to-last line is the frozen <sub> line"
    else
      fail "comment $n: second-to-last line is the frozen <sub> line"
    fi
    ids="$(printf '%s' "$marker" | sed -n 's/^<!-- agents:\(.*\) -->$/\1/p')"
    if [ -z "$ids" ]; then
      fail "comment $n: last line is an <!-- agents:... --> marker"
      continue
    fi
    pass "comment $n: last line is an <!-- agents:... --> marker"
    case $ids in
      *[[:space:]]*) fail "comment $n: marker pairs contain no spaces" ;;
      *) pass "comment $n: marker pairs contain no spaces" ;;
    esac
    bad=0
    old_ifs="$IFS"; IFS=','
    for pair in $ids; do
      agent="${pair%%:*}"
      rule="${pair#*:}"
      if [ "$agent" = "$pair" ] || [ -z "$agent" ] || ! printf '%s' "$rule" | grep -Eq -- "$RULE_RE"; then
        bad=1
      fi
    done
    IFS="$old_ifs"
    if [ "$bad" -eq 0 ]; then
      pass "comment $n: every agent:rule in the marker matches the rule regex"
    else
      fail "comment $n: every agent:rule in the marker matches the rule regex"
    fi
  done
fi

# --- Ledger (docs/contract.md `## Ledger`): fixtures/contract/ledger-{good,bad}.jsonl, one JSON object per line ---
# LEDGER_VALIDATOR may be set in the environment to swap the jq program; a
# reconcile step uses it to prove the cases can fail. It receives one line at a
# time and yields true or false.
LEDGER_GOOD="$FIX_DIR/ledger-good.jsonl"
LEDGER_BAD="$FIX_DIR/ledger-bad.jsonl"
# The default program lives in fixtures/contract/ledger-validator.jq, shared with
# test-ledger-append.sh. Why: two copies of the validator drift.
LEDGER_DEFAULT_VALIDATOR="$(cat "$FIX_DIR/ledger-validator.jq" 2>/dev/null)"
LEDGER_VALIDATOR="${LEDGER_VALIDATOR:-$LEDGER_DEFAULT_VALIDATOR}"
if [ -z "$LEDGER_VALIDATOR" ]; then
  fail "fixtures/contract/ledger-validator.jq exists and is not empty"
fi

# ledger_verdict <file> <line number>: prints the validator verdict for that line.
ledger_verdict() { sed -n "${2}p" "$1" | jq -r "$LEDGER_VALIDATOR" 2>/dev/null; }

if [ ! -f "$LEDGER_GOOD" ]; then
  fail "fixtures/contract/ledger-good.jsonl exists"
else
  n=0
  total="$(wc -l < "$LEDGER_GOOD" | tr -d ' ')"
  while [ "$n" -lt "$total" ]; do
    n=$((n + 1))
    ev="$(sed -n "${n}p" "$LEDGER_GOOD" | jq -r '.event' 2>/dev/null)"
    v="$(ledger_verdict "$LEDGER_GOOD" "$n")"
    if [ "$v" = "true" ]; then
      pass "good ledger line $n ($ev) passes the ledger validator"
    else
      fail "good ledger line $n ($ev) passes the ledger validator (got: ${v:-no verdict})"
    fi
  done
  if [ "$total" -ge 5 ]; then
    pass "ledger-good.jsonl has a line per event (found $total lines)"
  else
    fail "ledger-good.jsonl has a line per event (found $total lines)"
  fi
  # One fix_sent carries no why: the optional-why path stays covered.
  if jq -e 'select(.event == "fix_sent" and (has("why") | not))' "$LEDGER_GOOD" >/dev/null 2>&1; then
    pass "ledger-good.jsonl holds a fix_sent without why"
  else
    fail "ledger-good.jsonl holds a fix_sent without why"
  fi
fi

if [ ! -f "$LEDGER_BAD" ]; then
  fail "fixtures/contract/ledger-bad.jsonl exists"
else
  n=0
  for label in "commit with a 7-char oid" "gate with decision maybe" "writer_done with string gaps" "fix_sent with empty why" "line missing ts"; do
    n=$((n + 1))
    v="$(ledger_verdict "$LEDGER_BAD" "$n")"
    if [ "$v" = "false" ]; then
      pass "bad ledger line $n ($label) fails the ledger validator"
    else
      fail "bad ledger line $n ($label) fails the ledger validator (got: ${v:-no verdict})"
    fi
  done
  total="$(wc -l < "$LEDGER_BAD" | tr -d ' ')"
  if [ "$total" = "5" ]; then
    pass "ledger-bad.jsonl holds exactly the 5 named bad lines"
  else
    fail "ledger-bad.jsonl holds exactly the 5 named bad lines (found $total)"
  fi
fi

echo
echo "Passed: $PASSES  Failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
