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
| `agent` | string | The reviewer's name without any plugin prefix. |
| `severity` | string | `BLOCKER`, `WARNING` or `SUGGESTION`. |
| `file` | string | Path relative to the repo root. |
| `line` | integer | First line of the finding. |
| `end_line` | integer | Optional. Last line, when the finding spans lines. |
| `section` | string | The part of the doc or diff the finding sits in. |
| `rule` | string | A rule id (below). |
| `found` | string | What the code or doc says. |
| `why` | string | The concrete cost in this change. |
| `fix` | string | The change that removes the cost. |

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

- The `<sub>` line is fixed text. The marker lists one `<agent>:<rule>` pair per reviewer that raised the finding, comma-separated with no spaces, and each `<rule>` matches the rule id regex. Why: a thumbs-down or reply on a merged comment has to count against each rule that raised it, so the improver can tune the rubric from them (design spec section 7). A lone thumbs-down is recorded as evidence only; a maintainer's reply decides a rejection (`skills/improve-agents/references/metrics.md`).

## Ledger

One JSON object per line in the file named by `castor-config get ledger`. Writers append and never rewrite. Why: repos without a ledger keep none (spec section 4.8).

Every line has `ts` (matching `^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$`), `branch` and `event`. Valid means:

- `writer_done` has `agent`, `task`, and `gaps` and `deviations` as arrays;
- `fix_sent` has `agent`, `task`, `rule`, `source` and `file`;
- `gate` has `gate` in `spec|slice1|rule-map`, `item`, and `decision` in `accept|reject|change`;
- `commit` has `oid`, 40 lowercase hex characters, matching `^[0-9a-f]{40}$`;
- `why` is optional. It is omitted when there is none and never written empty.

Examples, one per event:

```json
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"writer_done","agent":"code-writer","task":"T1","gaps":[],"deviations":["used a flag"]}
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"fix_sent","agent":"code-writer","task":"T1","rule":"lld.tree-sibling","source":"review","file":"src/a.sh","why":"reviewer cost note"}
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"gate","gate":"slice1","item":"slice 1 shape","decision":"change","why":"split the parser"}
{"ts":"2026-01-02T03:04:05Z","branch":"feat/x","event":"commit","oid":"0123456789abcdef0123456789abcdef01234567"}
```

`source` on `fix_sent` is `check` when the fix answers a failed first check, otherwise the reviewer that raised it.

Path resolution: a relative ledger path resolves against the repo root, which is the parent of the absolute git common dir, so every worktree writes the same file. An absolute path is used as is. Why: a line written in a removed worktree is lost (spec D6).

Quoting: every free-text value goes through `jq --arg`, as a single-quoted shell word with each `'` written as `'\''`. A JSON array for `--argjson` is such a word too. Why: an unescaped `'` or `$` in a why or a deviation breaks the line or runs code.

Skip the write when `git branch --show-current` is empty (detached HEAD), because `branch` must be non-empty. The idiom is `if … fi`, not `[ … ] && { … }`, so it exits 0 when no ledger is set.

Append idiom, with the event fields varying per writer:

```bash
l=$("${CLAUDE_PLUGIN_ROOT}/shared/castor-config" get ledger); b=$(git branch --show-current); if [ -n "$l" ] && [ -n "$b" ]; then case $l in /*) ;; *) l="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/$l";; esac; mkdir -p "$(dirname "$l")"; jq -nc --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg b "$b" '{ts:$ts,branch:$b,event:"<event>", …}' >> "$l"; fi
```
