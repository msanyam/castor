# Review fan-out

The review procedure shared by `work-manager` (per slice) and `code-reviewer` (local and PR). The caller gives a diff range `range=<A>...<B>`. Why: one procedure with two callers keeps what a slice review and a PR review dispatch from drifting apart (design spec sections 5 and 6.1).

An agent that follows this file dispatches reviewers itself and never calls another orchestrator. Why: nesting three agents deep is unproven, and only two levels are proven (design spec section 6.1).

## Steps

1. **Pick.** Read the `reviewers:` block of the main checkout's `.claude/castor.yaml` with Read. Pick every entry whose `when:` matches the changed files in the range, or, with no `when:`, whose agent description matches the diff. Add `castor:lld-reviewer` with `mode=diff range=<range>` when the range adds files or functions.
2. **Announce.** Print the picks in one line before dispatching. Why: the human can see which reviewers ran and which did not (design spec section 5).
3. **Dispatch** the picked reviewers in one message, in the foreground, because a parent that dispatches in the background returns before its children finish (design spec section 5). Each reviewer gets its own first prompt line exactly as picked in step 1: `mode=diff range=<range>` for `castor:lld-reviewer`, `range=<range>` for the others. Never replace a picked line with a bare range. Why: `lld-reviewer` reads its mode from the first prompt line, so a dropped `mode=diff` means the diff-mode LLD review never runs (spec C5).
4. **Check status, then merge.** A reviewer that returns `## Status: BLOCKED` (for example `rubric unreadable`) or returns nothing is a failed review. Print one visible line naming it and the reason in the merged result, and never count it as clean. Why: a review run without its rubric looks clean and is not (spec D4). Then merge and dedupe the findings by `file:line` and rule: records that share a file, an overlapping or adjacent line range and a rule collapse into one, which keeps the highest severity and the narrowest line range. The merged record keeps every contributor's `<agent>:<rule>` pair. Why: a merged comment's thumbs-down or reply has to count against each rule that raised it, or the dropped rules look more precise than they are.
5. **Skip a missing agent** with a visible line naming it, and go on. Never fail the review for it. Why: a stale registry entry must not stop a review or a build (design spec section 4).
