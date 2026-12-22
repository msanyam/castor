# Castor contract

Version 1, tied to the manifest's `version` in `.claude/castor.yaml`. A change to a shape below bumps this version and the manifest's together. Why: reviewers, the PR-posting skill and the improver all read these shapes, and a silent change breaks whichever reader was not updated (design spec section 7).

## Finding

Every reviewer returns each finding as one JSON object. The objects go in one array.

```json
{
  "agent": "lld-reviewer",
  "severity": "WARNING",
  "file": "src/orders/service.py",
  "line": 42,
  "end_line": 48,
  "section": "Call-stack trees",
  "rule": "lld.sig-reused-misfit",
  "found": "The new path reuses load_order, which logs a not-found error for the old caller.",
  "why": "Every cancelled-order lookup pages the on-call with a false not-found.",
  "fix": "Split a quiet lookup out of load_order and call it from the new path."
}
```

| Key | Type | Rule |
|---|---|---|
| `agent` | string | The reviewer's name without any plugin prefix. It matches `^[a-z][a-z0-9-]*$` and contains no newline (see Rule id). A finding whose `agent` fails the pattern is dropped by pr-review before posting. Why: it is written into the `<!-- agents:... -->` marker with rule, and one pattern for every agent name in the marker (here and in contributors) keeps them from drifting; a reader of the contract alone could not tell what a violation costs. |
| `severity` | string | `BLOCKER`, `WARNING` or `SUGGESTION`. |
| `file` | string | Path relative to the repo root. |
| `line` | integer | First line of the finding: an integer of at least 1. A finding whose `line` is below 1 is dropped by pr-review before posting. Why: a reader of the contract alone could not tell what a violation costs. |
| `end_line` | integer | Optional. Last line, when the finding spans lines: an integer of at least line. pr-review removes a bad end_line and keeps the finding. |
| `section` | string | The part of the doc or diff the finding sits in. In a diff review, `section` is `Diff` unless the reviewer names a narrower part. Why: pr-review drops a finding with an empty `section`, so a diff-mode finding without one vanishes. |
| `rule` | string | A rule id (below). |
| `found` | string | What the code or doc says. |
| `why` | string | The concrete cost in this change. |
| `fix` | string | The change that removes the cost. |
| `contributors` | array of strings | Optional. Present only on a record merged from 2 or more reviewers, with at least 2 entries. Each entry is `<agent>:<rule>`: split on the first `:`, the agent part matches `^[a-z][a-z0-9-]*$` and the rest matches the rule id regex (§Rule id). The entries are distinct, and no entry contains `,`, `<`, `>` or a newline. Why: the marker must list every rule that raised the comment (§Tail); one rule regex for `rule` and `contributors` keeps them from drifting. The marker is a comma-joined list inside an HTML comment, so a comma splits one pair in two, `>` can close the comment early (`-->`), and a newline breaks the `[^ ]+` marker parse the improver uses. Repeated pairs would be counted twice by the improver. |

All string fields are non-empty.

- A reviewer drops any finding with no stated cost, so `why` is never empty. Why: a finding with no cost has nothing to justify its comment (design spec section 7).
- `BLOCKER` stops a merge, `WARNING` should be fixed, `SUGGESTION` is optional.

The text form, for a human reading a report, renders one object as:

```
[<SEVERITY>] <file>:<line or line-end_line> | <section>
Rule: <rule>
Found: <found>
Why: <why>
Fix: <fix>
```

## Rule id

A rule id matches this regex:

```
^(lld\.[a-z0-9-]+|guideline:[^#[:space:]]+#[a-z0-9-]+|new:[a-z0-9-]+|[a-z][a-z0-9-]*(:[A-Za-z0-9]+)?)$
```

A rule id contains no newline, and a finding whose rule id contains one is dropped by pr-review before posting. Why: jq's `$` matches before a final newline, so the regex alone accepts `x-y` followed by a newline, and a newline breaks the `[^ ]+` marker parse the improver uses; a reader of the contract alone could not tell what a violation costs.

| Form | Example | Meaning |
|---|---|---|
| `lld.<slug>` | `lld.tree-sibling` | An item in the shared LLD rubric. |
| `guideline:<path>#<anchor>` | `guideline:docs/guidelines/data.md#queries` | A heading in the repo's own guidelines. |
| `new:<slug>` | `new:retry-without-backoff` | A rule the reviewer saw broken that no rubric or guideline names yet. |
| `<tool>` or `<tool>:<code>` | `ruff:BLE001` | A linter or analyzer code. |

- The improver aggregates by rule id, never by agent name, so an agent can be renamed without losing its history. Why: design spec section 7.
- A finding whose rule does not match the regex is dropped before posting.

## Tail

Every posted inline comment ends with these two lines, in this order, as its last two lines:

```
<sub>Wrong here? 👎 or reply with one line on why; reasons tune the rubric.</sub>
<!-- agents:<agent>:<rule>[,<agent>:<rule>…] -->
```

- The `<sub>` line is fixed text. The marker lists one `<agent>:<rule>` pair per reviewer that raised the finding, comma-separated with no spaces, and each `<rule>` matches the rule id regex. Why: a thumbs-down or reply on a merged comment has to count against each rule that raised it, so the improver can tune the rubric from them (design spec section 7). A thumbs-down with no maintainer reply is ignored. With one, it goes to the classifier as extra evidence (`skills/improve-agents/references/metrics.md`).

## Ledger

One JSON object per line in the file named by `castor-config get ledger`. Writers append and never rewrite. Why: several worktrees write one file, and a rewrite drops a concurrent writer's line. A repo with no `ledger` key keeps none.

Every line has `ts` (matching `^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$`), `branch` and `event`. Valid means:

- `writer_done` has `agent`, `task`, and `gaps` and `deviations` as arrays;
- `fix_sent` has `agent`, `task`, `rule`, `source` and `file`;
- `gate` has `gate` in `spec|slice1|rule-map`, `item`, and `decision` in `accept|reject|change`;
- `commit` has `oid`, 40 lowercase hex characters, matching `^[0-9a-f]{40}$`;
- `why` is optional. Omit it when there is none. Writing it empty by any means other than the script's `--arg why ''` drop is a contract violation.

Examples, one per event:

```json
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"writer_done","agent":"code-writer","task":"T1","gaps":[],"deviations":["used a flag"]}
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"fix_sent","agent":"code-writer","task":"T1","rule":"lld.tree-sibling","source":"review","file":"src/a.sh","why":"reviewer cost note"}
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"gate","gate":"slice1","item":"slice 1 shape","decision":"change","why":"split the parser"}
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"commit","oid":"0123456789abcdef0123456789abcdef01234567"}
```

`source` on `fix_sent` is `check` when the fix answers a failed first check, otherwise the reviewer that raised it.

Path resolution: a relative ledger path resolves against the repo root, which is the parent of the absolute git common dir, so every worktree writes the same file. An absolute path is used as is. Why: a line written in a removed worktree is lost (spec D6).

Quoting: pass every free-text value as its own argv word to `shared/ledger-append`, as a single-quoted shell word with each `'` written as `'\''`. A JSON array for `--argjson` is such a word too. Never interpolate a value into a shell string or into JSON. Why: an unescaped `'` or `$` in a why or a deviation breaks the line or runs code, and the script hands each word to `jq --arg` verbatim.

Detached HEAD: the script skips the write, exits 0 and writes nothing when `git branch --show-current` is empty, because `branch` must be non-empty, and prints `ledger-append: skipped: detached HEAD, <event> NOT recorded` on stderr. It also exits 0 when no ledger is set, printing `ledger-append: skipped (no ledger configured)` on stdout. Why: a skipped write must not fail the caller, which would otherwise abort a commit or a slice over a missing ledger.

Append with `shared/ledger-append`; it owns the path resolution above, the skip rules, `ts` and `branch`, and the quoting. Why: one script owns the ledger path, branch skip and quoting, instead of four pasted copies that drift.

```bash
"${CLAUDE_PLUGIN_ROOT}/shared/ledger-append" [-C <dir>] <event> [--arg <key> <value>]... [--argjson <key> <json>]...
```

Contract: `-C` defaults to `.` and names the repo to write for. Exit 0 covers both a write and a skip. A write prints `ledger-append: wrote <event> to <path>` on stdout; a skip with no `ledger` key prints `ledger-append: skipped (no ledger configured)` on stdout, and a skip on a detached HEAD prints `ledger-append: skipped: detached HEAD, <event> NOT recorded` on stderr. Exit 1 is a cd, git, castor-config, jq, date, lock or write failure, with the cause on stderr. No line is written when jq fails; a write failure such as a full disk can still leave an unterminated line, and it exits 1. Exit 2 is usage, with the cause on stderr: a bad key (keys match `^[a-z_]+$`), a reserved key (`ts`, `branch`, `event`), a duplicate key, an unknown argument, a missing value or an empty `-C`. The script drops `--arg why ''`, so callers can pass `why` unconditionally; it drops only that form, not `--argjson why '""'`. Why: an empty `why` is a contract violation (above), and the script enforces only the `--arg` form.

Lock: the append is serialized with a `<ledger>.lock` directory. Why: lines over about 1 KB interleave across concurrent writers otherwise.
