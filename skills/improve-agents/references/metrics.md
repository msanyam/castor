# Metrics

Four metrics, printed on every run before the signal table. Why: they give a baseline from the first run, and each is one `jq` over data already gathered. Two have no consumer yet, and they stay anyway so the baseline exists when one does.

Every snippet here starts with `. "<run>/env.sh"`, per [sources.md](sources.md). Why: a fresh Bash call has no `SINCE` or `LEDGER`, and an unset window matches no ledger line.

Inputs: `$PRS` from the pull-request gather in sources.md, and the `$LEDGER` lines in the window. Print `truncated: <PR numbers>` from sources.md beside them. Why: a metric over a clipped PR reads low, and the reader must see which.

## Reviewer precision

Accepted marker comments over posted marker comments, per agent and per rule.

- Posted: a thread whose first comment ends with an `<!-- agents:... -->` marker. Count only the `agent:rule` pair classifier (a) names from the comment text, and drop the row when it can't name one. Why: a thumbs-down says nothing about a rule whose text the author never saw.
- Accepted: the thread is resolved and has no maintainer reply. An outdated thread is not counted as accepted; it stays `open`. Why: an outdated thread only says the line moved, so a maintainer who disagreed first must not be counted as agreeing.
- Rejected: a disagreeing reply from an `OWNER`, `MEMBER` or `COLLABORATOR`, as classifier (a) judges it. A thumbs-down counts only alongside such a reply, and is handed to the classifier as extra evidence. Why: only maintainers speak for the repo, and on a public repo any GitHub user can react, so outsiders could manufacture rejection signals.
- A thread with a maintainer reply goes to classifier (a), which says accept or reject. Print its count as `classify`. Why: a reply may agree or disagree, and a count can't tell which.
- A thread resolved with no maintainer reply is counted as accepted, and the guess is deliberate. Why: resolving is the only acceptance signal a thread gives without a reply, and dropping those threads would leave precision with no accepted rows.
- An open thread is neither. Print it as `open`.
- Per-rule rows come from the marker-comment snippet in sources.md, grouped by pair. Per-agent rows sum the pairs of one agent.
- With no marker comments in the window, print `n/a (no marker comments in window)`, not `0/0`. Why: `0/0` reads as zero precision.

```bash
. "<run>/env.sh"
jq '{skipped: {multi_pair: (map(select(.pairs | length > 1)) | length),
                no_pair: (map(select(.pairs | length == 0)) | length)},
     rules: (map(select(.pairs | length == 1) | . + {key: .pairs[0]}
  | . + {status: (if .maintainer_replies > 0 then "classify"
                  elif .resolved then "accepted" else "open" end)})
  | group_by(.key)
  | map({rule: .[0].key, posted: length,
         accepted: (map(select(.status == "accepted")) | length),
         classify: (map(select(.status == "classify")) | length),
         open: (map(select(.status == "open")) | length)}))}' "$ROWS"
```

`$ROWS` is the saved output of the marker-comment snippet in sources.md. Rows with several pairs are added after classifier (a) names the posted pair.

- Print `skipped` beside the table, and call the precision final only when `multi_pair` is 0 after classifier (a) has run. Why: the review orchestrator writes a multi-pair marker for every merged finding, so leaving them out would present single-agent precision as the overall figure.
- A row with `no_pair` is a marker that did not parse. Report it and leave it out. Why: counting it would credit a rule nobody can name.

## First-try pass rate

`writer_done` lines with no later `fix_sent` for the same (branch, task, agent) where `source` is `check`, over all `writer_done` lines.

- Join on (branch, task, agent). Why: each task has two `writer_done` lines, one per writer, and the ledger carries `agent` so each writer is scored on its own fixes.
- The first check is the orchestrator's first run on the writer's output. Why: only the orchestrator writes the ledger and it sees only what the writer returns, so a writer that fixes its own lint before returning is invisible.
- A `fix_sent` from a reviewer (`source` is not `check`) doesn't fail the first try. Why: a review finding is not a mechanical failure, and mixing them hides which one the writer is bad at.

## Fix rounds per task

`fix_sent` lines per (branch, task, agent), reported as mean and max.

- The denominator is every `writer_done` task, so a task with no fix counts as 0. Why: averaging only tasks that needed a fix makes a clean pipeline look worse than a noisy one.

```bash
. "<run>/env.sh"
if [ -z "$LEDGER" ] || [ ! -f "$LEDGER" ]; then echo "n/a (no ledger at ${LEDGER:-unset})"; else
jq -n --arg since "${SINCE}T00:00:00Z" '[inputs | select(.ts >= $since)] as $l
  | ($l | map(select(.event == "writer_done"))) as $done
  | ($l | map(select(.event == "fix_sent"))) as $fix
  | ($done | map(. as $d | {
      first_try: ([$fix[] | select(.branch == $d.branch and .task == $d.task and .agent == $d.agent
                                   and .source == "check" and .ts >= $d.ts)] | length == 0),
      rounds: ([$fix[] | select(.branch == $d.branch and .task == $d.task and .agent == $d.agent and .ts >= $d.ts)] | length)})) as $t
  | { writer_done: ($t | length),
      first_try_pass: (if ($t | length) == 0 then null else ($t | map(select(.first_try)) | length) end),
      fix_rounds_mean: (if ($t | length) == 0 then null else ($t | map(.rounds) | add / length) end),
      fix_rounds_max: (if ($t | length) == 0 then null else ($t | map(.rounds) | max) end),
      unmatched_fix_sent: ($fix | map(. as $f | select($done | any(.branch == $f.branch and .task == $f.task and .agent == $f.agent) | not)) | length) }' "$LEDGER"
fi
```

A `null` prints as `n/a (no writer_done lines in window)`, not `0`. Why: `0` reads as a zero pass rate, and the window simply has no tasks.

## Human change after done

On merged PRs with an identifiable Claude commit: lines in later commits that are not Claude, not merges, and not by an author ending `[bot]`, divided by lines in Claude commits. Report the median and a per-PR list.

- A commit is Claude's when its `oid` is in a ledger `{"event":"commit","oid":...}` line, or its message carries a `Co-Authored-By: Claude` trailer. Why: the pipeline's own commits carry no trailer, so the ledger line is the primary source, and without it every pipeline line would count as human.
- Later means after the PR's last Claude commit. Why: that commit is when the agents were done, so everything after it is human work on the agents' output.
- Lines are `additions + deletions`. A merge commit has more than one parent.
- A PR with no Claude commit is left out. When no PR in the window has one, print `n/a (no identifiable Claude commits)`. Why: otherwise the metric would count every pipeline line as human.

```bash
. "<run>/env.sh"
OIDS='[]'; [ -n "$LEDGER" ] && [ -f "$LEDGER" ] && OIDS=$(jq -sc '[.[] | select(.event == "commit") | .oid]' "$LEDGER")
jq --argjson oids "$OIDS" '
  def is_claude: (.commit.oid | IN($oids[])) or (.commit.message | test("Co-Authored-By: Claude"; "i"));
  def is_bot: any(.commit.authors.nodes[]; ((.user.login // .name // "") | endswith("[bot]")));
  def lines: .commit.additions + .commit.deletions;
  [ .[].data.search.nodes[]
    | . as $pr | .commits.nodes as $cs
    | ([range(0; $cs | length) | select($cs[.] | is_claude)] | max) as $last
    | select($last != null)
    | { pr: $pr.number,
        claude_lines: ([$cs[] | select(is_claude) | lines] | add),
        human_lines: ([$cs[$last + 1:][]
          | select((is_claude | not) and (is_bot | not) and (.commit.parents.totalCount < 2)) | lines]
          | add // 0) }
    | . + {ratio: (.human_lines / (if .claude_lines == 0 then 1 else .claude_lines end))} ]
  | {per_pr: ., median: ([.[].ratio] | sort
      | if length == 0 then null
        else (.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2 end)}' "$PRS"
```

A `null` median prints as the `n/a` line above.
