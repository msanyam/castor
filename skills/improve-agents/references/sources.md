# Gather commands

Used by the gather and classify steps of `agents/agents-improver.md`. `<run>` is the absolute run directory from the agent's prompt. Every snippet after the first begins with `. "<run>/env.sh"` and writes to files in that directory. Why: shell variables don't survive between Bash calls, and an unset window or path matches nothing, which looks the same as a quiet fortnight.

## Window and paths

```bash
RUN="<run>"; mkdir -p "$RUN"
SINCE="<since>"   # YYYY-MM-DD from the prompt
[[ "$SINCE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "bad since '$SINCE'"; exit 1; }
CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
ROOT=$(git rev-parse --path-format=absolute --git-common-dir) && [ -n "$ROOT" ] || { echo "cannot find the main checkout"; exit 1; }
ROOT=$(dirname "$ROOT")
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner)
[ -n "$REPO" ] || { echo "gh repo view gave no repo; check gh auth"; exit 1; }
ENC=$(printf %s "$ROOT" | sed 's/[^A-Za-z0-9]/-/g')
[ "${#ENC}" -le 200 ] || { echo "ENC is over 200 characters; Claude Code hashes such project names, so the project dir cannot be matched by name"; exit 1; }
LEDGER=$("${CLAUDE_PLUGIN_ROOT}/shared/castor-config" get ledger) || { echo "castor-config get ledger failed; its message is above"; exit 1; }
case "$LEDGER" in ""|/*) ;; *) LEDGER="$ROOT/$LEDGER" ;; esac
printf 'RUN=%q\nSINCE=%q\nCFG=%q\nROOT=%q\nREPO=%q\nENC=%q\nLEDGER=%q\nQUERY=%q\nPRS=%q\nROWS=%q\nTR=%q\n' \
  "$RUN" "$SINCE" "$CFG" "$ROOT" "$REPO" "$ENC" "$LEDGER" "$RUN/query.graphql" "$RUN/prs.json" "$RUN/rows.json" "$RUN/tr.jq" > "$RUN/env.sh"
echo "since=$SINCE cfg=$CFG ledger=${LEDGER:-none}"
```

- `SINCE` arrives already validated and capped at 30 days by the caller, and the snippet re-checks its shape. Why: a garbage value matches nothing, which looks the same as a quiet fortnight.
- `ROOT` is the main checkout, not the working directory, and a relative ledger path resolves against it (spec D6). Why: D6 gives the cost: a line written in a removed worktree is lost.
- `REPO` and `ENC` come from the checkout, never a constant. An empty `ROOT` or `REPO`, or a failed `castor-config`, stops the run with a message, so `ENC` has no empty-case guard. `ENC` is `ROOT` with every non-alphanumeric character replaced by `-`. Why: a non-empty `ROOT` can't encode to an empty `ENC`, and an unset window or path matches nothing, which looks the same as a quiet fortnight. Claude Code truncates a project directory name over 200 characters and appends a hash (verified against the installed binary 2.1.285, `replace(/[^a-zA-Z0-9]/g,"-")` plus a 200-character cap), so no match is possible by name and the snippet stops when `ENC` is longer. Why: an empty match reads like a quiet fortnight. A worktree directory (`$ENC--worktrees-<name>`) can pass 200 characters while `ENC` does not; it is not matched by name and is found only if a session recorded it (known limit).
- Memories: `*.md` files under `memory/` in each project directory from the next snippet, newer than `$SINCE`, plus `.claude/agent-memory/` when it exists.
- A project directory is read only when its name is exactly `$ENC`, its name is `$ENC` followed by `--worktrees-`, or a session in this repo recorded it. Never match `$ENC*`. Why: a prefix match also reads a sibling repo whose path starts with this one.
- `shared/history-dirs` records each session's project directory in the git common dir at session start. Why: deleting a worktree leaves its project directory, a worktree outside `.worktrees/` is never matched by name, and once it is deleted nothing else links the directory to the repo. A worktree outside `.worktrees/` deleted before any castor session ran in it with this version stays unfindable (known limit). Why: nothing recorded its directory.

```bash
. "<run>/env.sh"
DIRS=$("${CLAUDE_PLUGIN_ROOT}/shared/history-dirs" list "$CFG/projects" "$ENC") || { echo "history-dirs list failed; its message is above"; exit 1; }
if [ -n "$DIRS" ]; then printf '%s\n' "$DIRS"; else echo "no Claude project dir for $ENC"; fi
```
- An empty `LEDGER`, or a path where `[ -f "$LEDGER" ]` fails, means the repo keeps none. Print the resolved path, and treat the three ledger metrics as `n/a (no ledger)`. Why: a missing file reads as zero fixes, which would report a perfect first-try pass rate.

## Ledger

Only the castor writers append to it, one JSON line per event, and every line carries `branch`. The shapes are in the plugin's `docs/contract.md` under Ledger.

```bash
. "<run>/env.sh"
if [ -n "$LEDGER" ] && [ -f "$LEDGER" ]; then jq -c --arg since "${SINCE}T00:00:00Z" 'select(.ts >= $since)' "$LEDGER"
else echo "n/a (no ledger at ${LEDGER:-unset})"; fi
```

- `rule` is a rubric id, `guideline:<path>#<anchor>`, a tool code (`ruff:BLE001`), or `new:<slug>`.
- `source` is the reviewer that raised the fix, or `check` when the task's first check failed.
- On a `gate` line, `why` is present only when the human gave one. A missing `why` is a decision with no stated reason, not a missing field.

## Pull requests (one paginated HTTP GraphQL call)

Write the query to a temp file, then page it with `gh`. `$endCursor` must keep that name, because `--paginate` fills it.

```bash
. "<run>/env.sh"
cat > "$QUERY" <<'EOF2'
query($q: String!, $page: Int!, $endCursor: String) {
  search(query: $q, type: ISSUE, first: $page, after: $endCursor) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes {
      ... on PullRequest {
        number
        mergedAt
        headRefName
        reviewThreads(first: 50) {
          totalCount
          pageInfo { hasNextPage }
          nodes {
            isResolved
            isOutdated
            path
            comments(first: 20) {
              totalCount
              nodes {
                body
                createdAt
                authorAssociation
                author { login }
                reactions(first: 1, content: THUMBS_DOWN) { totalCount }
              }
            }
          }
        }
        commits(first: 100) {
          totalCount
          pageInfo { hasNextPage }
          nodes {
            commit {
              oid
              message
              additions
              deletions
              parents { totalCount }
              authors(first: 5) { nodes { name user { login } } }
            }
          }
        }
      }
    }
  }
}
EOF2
gh api graphql --paginate --slurp -F page=25 -f query="$(cat "$QUERY")" \
  -f q="repo:$REPO is:pr is:merged merged:>=$SINCE" > "$PRS" \
  || { echo "gather failed: gh exited $?"; exit 1; }
jq -e 'type == "array" and length > 0 and all(.[]; .data.search != null)' "$PRS" > /dev/null \
  || { echo "gather failed: no GraphQL data in $PRS"; exit 1; }
jq -r '"fetched \([.[].data.search.nodes[]] | length) of \(.[0].data.search.issueCount) PRs"' "$PRS"
```

- The redirect empties `$PRS` before `gh` runs, so the two checks stop the run on a failed or empty response, and the `fetched` line shows a short read. Why: an empty file makes every later snippet print nothing, which reads as a quiet window.
- Page shape is 25 PRs x (50 threads x 20 comments x 1 reaction count, plus 100 commits x 5 authors), about 66,000 nodes. Why: GitHub rejects a query whose worst-case node count exceeds 500,000, and 100 x 100 x 100 would be 1,000,000.
- Reactions are fetched as the thumbs-down count only (`content: THUMBS_DOWN`). Why: a count can't be clipped by a page size the way a list of the first ten reactions can, and it is the only reaction the metrics read.
- On `HTTP 502`, rerun once, then rerun with `-F page=10`. Why: a full page of busy PRs can exceed the server's time budget, and a smaller page costs one more HTTP call per 25 PRs, still bounded by the 30-day cap.
- Search returns at most 1,000 results. If `issueCount` reaches it, say so in `## Metrics` and gather no further. Why: results past it are dropped without an error, so a busy window would read as quiet.
- `PRS` is an array of pages. Every snippet below reads it as `jq ... "$PRS"`.
- Never fetch a second page per PR. Print the truncated PRs and stop fetching. Why: that is an HTTP call inside a loop over unbounded input.

```bash
. "<run>/env.sh"
jq -r '[.[].data.search.nodes[]
  | select(.reviewThreads.pageInfo.hasNextPage or .commits.pageInfo.hasNextPage
           or any(.reviewThreads.nodes[]; .comments.totalCount > 20))
  | .number] | if length == 0 then "truncated: none" else "truncated: " + (map(tostring) | join(", ")) end' "$PRS"
```

### Marker comments and their feedback

One row per thread whose first comment ends with a `<!-- agents:... -->` marker. Rows with several pairs go to classifier (a), which names the pair whose text was posted. Why: the review orchestrator lists every contributor of a merged finding in the marker, but the comment carries one agent's text.

```bash
. "<run>/env.sh"
jq '[ .[].data.search.nodes[] | .number as $pr
  | (.reviewThreads.nodes | to_entries[])
  | select(.value.comments.nodes[0].body | test("<!-- agents:"))
  | .key as $i | .value as $t | $t.comments.nodes[0] as $c
  | { thread: "\($pr):\($i)", pr: $pr,
      pairs: ([first($c.body | capture("<!-- agents:(?<m>[^ ]+) -->").m, "") | split(",")[] | select(length > 0)]),
      outdated: $t.isOutdated, resolved: $t.isResolved,
      thumbs_down: $c.reactions.totalCount,
      maintainer_replies: ([$t.comments.nodes[1:][]
        | select(.authorAssociation | IN("OWNER", "MEMBER", "COLLABORATOR"))] | length) } ]' "$PRS" > "$ROWS"
```

- A thumbs-down is recorded but is not a rejection by itself: metrics.md counts it only alongside a reply from `OWNER`, `MEMBER` or `COLLABORATOR`. Why: on a public repo any GitHub user can react, so outsiders could manufacture rejection signals.
- A marker that does not parse yields `pairs: []`, not a missing row. Why: a dropped row is posted, accepted and rejected nowhere, and nothing would report it.

### Marker threads that need a verdict (classifier a input)

Threads from the snippet above with `maintainer_replies > 0` or more than one pair. Why: these are the rows metrics.md sends to classifier (a), and no other snippet carries their text.

```bash
. "<run>/env.sh"
jq -c --slurpfile rows "$ROWS" '[ .[].data.search.nodes[] | .number as $pr
  | (.reviewThreads.nodes | to_entries[])
  | { thread: "\($pr):\(.key)", comments: .value.comments.nodes } ]
  | map(. as $t | select($rows[0] | any(.thread == $t.thread and (.maintainer_replies > 0 or (.pairs | length) > 1))))
  | .[] | { thread, posted: .comments[0].body[0:1000],
            replies: [.comments[1:][] | select(.authorAssociation | IN("OWNER", "MEMBER", "COLLABORATOR"))
              | {assoc: .authorAssociation, body: .body[0:1000]}] }' "$PRS"
```

### Replies and unmarked comments (classifier a input)

Only `OWNER`, `MEMBER` and `COLLABORATOR` comments are kept. Why: a drive-by comment is not a verdict, and outside text stays out of the classifier's prompt.

```bash
. "<run>/env.sh"
jq -c '.[].data.search.nodes[] | .number as $pr | .reviewThreads.nodes[]
  | select(.comments.nodes[0].body | test("<!-- agents:") | not)
  | {pr: $pr, path, resolved: .isResolved, outdated: .isOutdated,
     comments: [.comments.nodes[] | select(.authorAssociation | IN("OWNER", "MEMBER", "COLLABORATOR"))
       | {assoc: .authorAssociation, body: .body[0:1000]}]}
  | select(.comments | length > 0)' "$PRS"
```

### Commits (classifier b input and the human-change metric)

```bash
. "<run>/env.sh"
jq -c '.[].data.search.nodes[] | {pr: .number, commits: [.commits.nodes[].commit
  | {oid, additions, deletions, merge: (.parents.totalCount > 1),
     authors: [.authors.nodes[] | (.user.login // .name)],
     claude: (.message | test("Co-Authored-By: Claude"; "i"))}]}' "$PRS"
```

Fetch a human follow-up commit's diff with `git show <oid>` (fetch `origin` first). Hand classifier (b) the diff beside the Claude commit it follows, never the commit message alone. Why: a message says what the human meant to change, and the rule is in what the Claude commit got wrong.

## Transcripts

Human messages under 1,000 characters in the window, each with the assistant text or tool name before it. Sidechain (subagent) lines are skipped. Why: a subagent's prompt is written by an agent, not a human, so it carries no human correction.

```bash
. "<run>/env.sh"
set -o pipefail
cat > "$TR" <<'EOF2'
def text_of: if type == "string" then . else ([.[]? | select(.type == "text") | .text] | join(" ")) end;
foreach (inputs | select(.isSidechain != true)) as $l ({prev: "", out: null};
  if $l.type == "assistant" then
    ($l.message.content | map(if .type == "text" then .text
                              elif .type == "tool_use" then "[tool_use " + .name + "]" else empty end)
     | join(" ")) as $a
    | .prev = (if $a == "" then .prev else $a[0:300] end) | .out = null
  elif $l.type == "user" and ($l.isMeta != true) and ($l.toolUseResult == null) then
    ($l.message.content | text_of) as $t
    | .out = (if ($t | length) > 0 and ($t | length) < 1000
                 and ($t | test("^<(system_instruction|command-|local-command|system-reminder)") | not)
                 and $l.timestamp >= $since
              then {ts: $l.timestamp[0:10], before: .prev, user: $t} else null end)
  else .out = null end;
  .out | select(. != null))
EOF2
DIRS=$("${CLAUDE_PLUGIN_ROOT}/shared/history-dirs" list "$CFG/projects" "$ENC") || { echo "history-dirs list failed; its message is above"; exit 1; }
if [ -z "$DIRS" ]; then echo "no Claude project dir for $ENC"; else
  printf '%s\n' "$DIRS" | while IFS= read -r d; do
    for f in "$d"/*.jsonl; do
      [ -f "$f" ] && [ -n "$(find "$f" -newermt "$SINCE")" ] || continue
      jq -R -c 'fromjson?' "$f" | jq -nc --arg since "${SINCE}T00:00:00Z" -f "$TR" \
        || echo "transcripts: jq failed on one file, so the list above is partial" >&2
    done
  done
fi
```

- Transcripts are one JSON object per line. Human turns have `type: "user"` and no `toolUseResult`. A tool result has `toolUseResult`.
- Output carries the date only, never the session id or path. Why: evidence cites a date, and the session id adds nothing a reader can check.
- Do not print a transcript line you did not need. Why: the guard on credentials and personal data applies to everything the agent reads, not only what it quotes.
- Each file is read through `jq -R 'fromjson?'` and the loop skips an empty file list. Why: one malformed line would otherwise abort the whole file, and an empty list would leave `jq` waiting on stdin.
- The snippet sets `pipefail`, so the `||` after the two-`jq` pipe sees a failure of the first `jq`. Why: without `pipefail` only the last command's status is tested, so an unreadable input never fires the "partial" message.

## Diagnose reports

Reports written by `diagnose-castor` for this repo in the window. A report counts when its `Repo:` line equals `$ROOT` and `Written:` is on or after `SINCE`.

```bash
. "<run>/env.sh"
for f in "$HOME"/.castor/diagnose-castor/*/report.md; do
  [ -f "$f" ] || continue
  r=$(sed -n 's/^Repo: //p' "$f" | head -n 1); w=$(sed -n 's/^Written: //p' "$f" | head -n 1)
  [ "$r" = "$ROOT" ] && [[ "${w%%T*}" > "$SINCE" || "${w%%T*}" = "$SINCE" ]] || continue
  printf '%s\t%s\n' "${w%%T*}" "$(sed -n 's/^Implicated: //p' "$f" | head -n 1)"
done
```

- One report gives one signal per castor skill or agent on its `Implicated:` line, and `none` gives no signal. A target owned by the plugin only ever becomes a patch in the PR body. Why: the reports are kept minimal (spec D17), and a repo cannot ship an edit to the plugin.
- Output carries the report date and the `Implicated:` value only, never the session id or path. Why: evidence cites a date, and a report's session id adds nothing a reader can check.
- A report with no `Repo:` line is skipped. Why: it predates the header, and matching it to this repo would be a guess.

## Classifier output shapes

Each haiku agent returns one JSON line per item and nothing else. Why: the agent parses the lines with jq, and prose breaks the parse.

```json
{"rule":"<rubric id | guideline:<path>#<anchor> | new:<slug>>","verdict":"accept|reject|miss|rule|unrelated|preference","ref":"PR #<n> | ledger <ts> | <date>","why":"<the reason given, in one sentence, with no names or identifiers>"}
```

- `why` is empty when the human gave none. Classifier (a) never invents one. Why: an invented reason would pass the guard that every edit cites evidence.
- Classifier (a) adds `"thread":"<pr>:<index>"` for a marker thread, and `"pair":"<agent>:<rule>"` for a multi-pair marker. Why: the thread id joins the verdict back to its `$ROWS` row, and the pair says which rule the posted text states.
- The agent counts lines that fail `jq .` or lack `rule` and `verdict`, drops them, and prints `classifier <a|b|c>: N unparsed`. A classifier that returns nothing is reported the same way. Why: a dropped slice looks the same as a slice with no feedback.
