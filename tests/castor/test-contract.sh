#!/usr/bin/env bash
# Tests for docs/contract.md C6 (Finding and rule id). The jq validator below is
# the contract in executable form: C6 keys, severity set, integer lines and the
# rule-id regex. The fixtures hold good and bad findings; no network.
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

# The C6 rule-id regex, verbatim; a case below checks docs/contract.md holds the same string.
RULE_RE='^(lld\.[a-z0-9-]+|guideline:[^#[:space:]]+#[a-z0-9-]+|new:[a-z0-9-]+|[a-z][a-z0-9-]*(:[A-Za-z0-9]+)?)$'
CONTRACT="$SCRIPT_DIR/../../docs/contract.md"

# The validator takes one finding object and yields true or false.
# C6 Finding: agent, severity, file, line, section, rule, found, why, fix, with
# end_line optional. line and end_line are integers, the rest non-empty strings.
VALIDATOR='
def nes: type == "string" and length > 0;
def int: type == "number" and . == floor;
def rule_ok: nes and test($re);
type == "object"
and (.agent | nes)
and (.severity | . == "BLOCKER" or . == "WARNING" or . == "SUGGESTION")
and (.file | nes)
and (.line | int)
and ((has("end_line") | not) or (.end_line | int))
and (.section | nes)
and (.rule | rule_ok)
and (.found | nes)
and (.why | nes)
and (.fix | nes)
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

echo "castor contract (C6 finding)"

if ! command -v jq >/dev/null 2>&1; then
  fail "jq is installed"
  echo
  echo "Passed: $PASSES  Failed: $FAILURES"
  exit 1
fi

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

# --- boundaries of C6 beyond the fixtures -------------------------------------
expect_valid "a finding without end_line passes" '.'
expect_valid "an integer end_line passes" '. + {end_line: 5}'
expect_invalid "a string end_line fails" '. + {end_line: "5"}'
expect_invalid "a string line fails" '.line = "3"'
expect_invalid "a fractional line fails" '.line = 3.5'
expect_valid "severity BLOCKER passes" '.severity = "BLOCKER"'
expect_valid "severity WARNING passes" '.severity = "WARNING"'
expect_valid "severity SUGGESTION passes" '.severity = "SUGGESTION"'
expect_invalid "lower-case severity fails" '.severity = "warning"'

# Rule ids: accepted and rejected forms for each alternative of the C6 regex.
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

# The contract and this test must not drift: the regex above appears verbatim in contract.md.
if [ -f "$CONTRACT" ] && grep -qF -- "$RULE_RE" "$CONTRACT"; then
  pass "docs/contract.md holds the validator rule-id regex verbatim"
else
  fail "docs/contract.md holds the validator rule-id regex verbatim"
fi

# Every key is required except end_line.
for k in agent severity file line section rule found why fix; do
  expect_invalid "a finding missing '$k' fails" "del(.$k)"
done

# --- posted-comment Tail (C6): fixtures/contract/comments.txt -------------------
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

# --- Ledger (C7): fixtures/contract/ledger-{good,bad}.jsonl, one JSON object per line ---
# LEDGER_VALIDATOR may be set in the environment to swap the jq program; a
# reconcile step uses it to prove the cases can fail. It receives one line at a
# time and yields true or false.
LEDGER_GOOD="$FIX_DIR/ledger-good.jsonl"
LEDGER_BAD="$FIX_DIR/ledger-bad.jsonl"
LEDGER_DEFAULT_VALIDATOR='
def nes: type == "string" and length > 0;
def arr: type == "array";
def ts_ok: nes and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
def why_ok: (has("why") | not) or (.why | nes);
def by_event:
  if .event == "writer_done" then (.agent | nes) and (.task | nes) and (.gaps | arr) and (.deviations | arr)
  elif .event == "fix_sent" then (.agent | nes) and (.task | nes) and (.rule | nes) and (.source | nes) and (.file | nes)
  elif .event == "gate" then (.gate | . == "spec" or . == "slice1" or . == "rule-map") and (.item | nes) and (.decision | . == "accept" or . == "reject" or . == "change")
  elif .event == "commit" then (.oid | nes and test("^[0-9a-f]{40}$"))
  else false end;
type == "object" and (.ts | ts_ok) and (.branch | nes) and (.event | nes) and why_ok and by_event
'
LEDGER_VALIDATOR="${LEDGER_VALIDATOR:-$LEDGER_DEFAULT_VALIDATOR}"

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
      pass "good ledger line $n ($ev) passes the C7 validator"
    else
      fail "good ledger line $n ($ev) passes the C7 validator (got: ${v:-no verdict})"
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
      pass "bad ledger line $n ($label) fails the C7 validator"
    else
      fail "bad ledger line $n ($label) fails the C7 validator (got: ${v:-no verdict})"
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
