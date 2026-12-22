---
name: code-review
description: Use when the user runs /castor:code-review to get a local review of the current checkout's changes against the base branch, with findings printed in the terminal.
disable-model-invocation: true
---

# /castor:code-review

Review everything this branch changes, committed or not, and print the result. Nothing is posted anywhere.

The human runs this skill. Why: it sits beside the built-in `/code-review`, and a model-invocable twin would compete with it (spec D8).

## Run

1. Dispatch one agent, in the foreground, with this exact first prompt line and no other content:

   ```
   Agent castor:code-reviewer "local"
   ```

   - Do not summarise the diff or pass your own findings. Why: a brief that carries conclusions anchors the reviewer on them, and the reviewer computes its own range.
   - Do not create a worktree. The reviewer reads the current checkout. Why: the reviewer's local mode uses none (spec §4.6).
2. Read its return. It has the headings `## Agents`, `## Findings`, `## Body` and `## Pre-existing`. Findings are one fenced JSON array, in the shape of `${CLAUDE_PLUGIN_ROOT}/docs/contract.md` §Finding.
3. If the return is `## Status: BLOCKED`, or `## Findings` holds no JSON array, print the return as it is and stop. Do not retry or review the diff yourself. Why: a retry hides the failure, and a main-thread review skips the reviewers the agent picked.
4. Print the result in the order below.

## Print

1. `## Body` as the reviewer wrote it.
2. `## Agents`: which reviewers ran, failed or were skipped. Print a failed reviewer as failed. Why: a review that silently lost a reviewer reads as a clean pass.
3. One block per finding, sorted BLOCKER, then WARNING, then SUGGESTION, in this text form (design §7):

   ```
   [BLOCKER|WARNING|SUGGESTION] <file>:<line> | <section>
   Rule:  <rule>
   Found: <found>
   Why:   <why>
   Fix:   <fix>
   ```

   - Write `<line>` as `<line>-<end_line>` when the finding has `end_line`.
   - Print every finding the agent returned. Do not drop, merge, reword or re-rank them. Why: the reviewer already dropped findings with no stated cost (design §7), and a second filter loses findings nobody can recover.
   - A finding with an empty `why` is a contract break. Print it, and say that the reviewer broke the contract. Why: hiding it keeps the reviewer from being fixed.
4. `## Pre-existing`, under its own heading, after the findings. Why: problems the diff did not cause are shown but are never posted (spec §4.6).
5. End with one line of counts: `<b> blockers, <w> warnings, <s> suggestions`. With no findings, say `No findings.` and still print `## Agents`.

## Never

- Never post, comment on a PR, or call `gh`. Why: posting belongs to `/castor:pr-review`, where invoking the skill is the consent to post (spec D8).
- Never edit files, stage or commit. Why: a review that changes the tree under review makes its own line numbers stale.
- Never run the review in this thread, or add findings of your own. Why: the findings must come from the contract's shape, and a main-thread finding has no `agent` or `rule` for the improver to aggregate (design §7).
