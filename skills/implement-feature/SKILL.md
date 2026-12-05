---
name: implement-feature
description: Use when about to change code - a feature, a fix, or a refactor - before reading code for it or writing a plan
---

# Implement Feature

Every code change starts here. Step 0 sizes the task and routes it.

## Step 0: Size the task

Use the task itself: files, layers, new logic, and whether it adds an interface or schema.

**Bugs.** Run `castor:systematic-debugging` first. Stop it once its Phase 3 confirms the root cause, before its Phase 4 fixes anything. Then come back to step 0 and size the fix. Why: `systematic-debugging` writes and verifies the fix itself, so a fix that adds an interface would skip the doc route.

| Kind | When | Route |
|---|---|---|
| One-shot, Tier 0 | One file, a small localized fix, no new logic. | Edit directly. Run the existing tests. |
| One-shot, Tier 1 | One task, one layer, 1-3 files, no new interface or schema. | Run the existing tests, then `castor:test-driven-development` in the main thread, before any edit. |
| Doc work | Everything else, and every greenfield task. | Doc-work route below. |

- A layer is a lane: backend, frontend, infra, or migration. Endpoint, service and repository are one backend lane. Why: tiers split agents by lane, and counting code layers would push a one-endpoint change past Tier 1.
- Existing test assertions updated for the same change don't count as files. Why: a label rename that also edits its test assertion would otherwise read as a bigger task.
- An interface is a contract that another task or component consumes: an API route, a schema, a queue payload, or a signature shared across tasks. A new function that only its own task calls is not one, and neither is a UI element no other task consumes. Why: docs pay off only when there is an interface to freeze, because parallel agents must agree on signatures.
- When signals disagree, take doc work. Why: an under-sized task skips the gate that catches a bad shape.
- If the request fully specifies its interfaces (names and signatures), they count as frozen. Follow a method the user states, even across 2 or more tasks, and keep the work one-shot. Why: as in the interface bullet.

## One-shot route

Implement, run `castor:verification-before-completion`, then stop. No spec, no plan, no reviewers. Why: five sentinels exercise this route, and moving it into a subagent changes which transcript holds the skill calls the graders check.

Exits:

- Existing tests fail before the edit: report it. Do not proceed silently.
- The work grows past Tier 1, or touches an interface mid-edit: stop, say so, and switch to the doc-work route.

## Doc-work route

1. **`castor:brainstorming`**, with these overrides:
   - Its own "Size the Work" table does not apply. Doc work always writes the design doc.
   - If the user opts out of questions, write the spec from stated assumptions and continue.
   - Skip the HARD-GATE approval wait. The gate in step 4 replaces it.
   - Do not commit the spec.
   - Skip the builder-check hand-over to the human. Its open questions go into the gate report.
   - Stop after the spec is written. Do not let it call `castor:writing-plans`. Step 2 does. Why: the plan opens with the design writers' output, which needs the spec first, and upstream brainstorming is not edited (merge conflicts).

   Then, in one message, dispatch `castor:lld-writer` and `castor:hld-writer` in the foreground, each with the prompt `mode=plan spec=<abs spec path>`. Why: the LLD is drawn by a writer that self-checks against the shared rubric, so the plan starts from a checked shape. The HLD writer needs only the spec, so it runs beside it at no extra cost.
   - Status BLOCKED or NEEDS_CONTEXT from either: stop and report to the human. Why: a plan written without its LLD skips the shape check.

   Do not pause between the spec and the plan.
2. **`castor:writing-plans`**, invoked here, told up front that the execution method is subagent-driven. Why: the human fixed the method, and the skill skips its execution-mode question when a method is supplied. Overrides:
   - The "Please review the plan" pause folds into the gate.
   - Drop the Commit steps in its task template.
   - The plan opens with the `lld-writer` output, verbatim: the file-tree diff, the call-stack trees, the contracts and the slices. The `hld-writer` output follows it, verbatim. Both writers' open questions go to the gate report. Why: a human checks a tree in minutes, and a rewritten tree is no longer the one the writer self-checked.
   - Keep the writer's slices. Slice 1 is a tracer through every layer. Each slice has at most about 300 production lines, a header stating production and test counts, and a Try-it. Each stub names the slice that removes it. Why: a slice confined to one layer can't be tried until the last one lands; a human reviews 100-200 lines of new design at a time; a stub that no slice owns ships.
   - Group tasks by those slices.
   - Every rule carries its why. Why: a bare rule can only be obeyed or broken; a rule with its reason can be applied to a case it didn't name.
3. **Reviews.** In one message, dispatch `castor:spec-reviewer` and `castor:lld-reviewer`, both in the foreground.
   - `spec-reviewer` prompt: the absolute spec path, the absolute plan path, and `review both`. The agent reads CLAUDE.md itself.
   - `lld-reviewer` prompt: `mode=doc plan=<abs plan path>`.
   - Nothing else goes in either prompt: no summary, no history. Why: a summary biases the reviewer toward the writer's view.
   - Foreground only. Why: a parent that dispatches in the background returns before its children finish.
4. **Human gate.** Report in this order:
   1. paths and a one-paragraph summary;
   2. the LLD trees, verbatim;
   3. the slices with their Try-its;
   4. every finding and the builder check's open questions, each with an accept or reject recommendation and its reason.

   Exits. Why: a missing exit leads to an unreviewed rewrite at the gate, or to restarting brainstorming.
   - A reviewer returns BLOCKED: still go to the gate, with the blocker shown first and a recommendation.
   - The human requests changes: apply them. If anything beyond the accepted findings changed, re-run both reviewers, then gate again.

   Wait for approval. An earlier "continue" or "auto-approve" doesn't count. Why: the gate is the one place a human checks the shape before code exists.

   Ledger: per decided item, append one `gate` line. Here `gate` is `"spec"`; step 5 writes `"slice1"`. Call `"${CLAUDE_PLUGIN_ROOT}/shared/ledger-append" gate --arg gate '<gate>' --arg item '<item>' --arg decision '<accept|reject|change>' --arg why '<human reason>'`. When the human gave no why, pass `--arg why ''` instead; the script drops it. Why: a model that pastes `'<why or empty>'` literally writes that text as a valid non-empty why. Why: one script owns the ledger path, branch skip and quoting (`docs/contract.md` §Ledger). On a non-zero exit, stop, report its stderr to the human, do not retry, and do not continue as if the line was written. Why: a lost line reads as zero fixes and a perfect first-try pass rate to agents-improver. Exit 0 with a `skipped` message means nothing was recorded: do not report "ledger appended", and report what the script printed verbatim. Why: a skip and a write both exit 0.
5. **After approval**, loop over the slices n = 1..N. Why: `work-manager` runs one slice per dispatch, so the loop and the human gate live where the human is.
   - Dispatch `castor:work-manager` in the foreground with the prompt `plan=<abs plan path> slice=<n> prior=<abs path of slice n-1's saved report, or none> spec-review=done`. Why: the agent keeps no state of its own, and a missing `spec-review=done` makes it return BLOCKED.
   - Write its report to `.superpowers/sdd/<plan stem>/slice-<n>-report.md`. Why: the next slice reads it as `prior`.
   - Status BLOCKED or NEEDS_CONTEXT: stop the loop and report to the human. Why: a later slice built on a stuck one compounds the rework.
   - After slice 1, hold the human gate: show the Try-it result, the deviations and the line counts, and wait, then append the `gate` line from step 4. On "change", re-dispatch slice 1. Why: slice 1 is the cheapest point to learn the shape is wrong.

6. **Ship**, only after the human says ship. Why: one-shot work is never committed (Phase 3, Unjustified 4).
   - Run `${CLAUDE_PLUGIN_ROOT}/shared/castor-config list ship` as its own command. On a non-zero exit, stop and report its stderr. Why: a malformed manifest would otherwise silently replace the repo's configured ship sequence with the default. Each output line is a skill name.
   - Empty output with exit 0: use `castor:commit`, then `castor:share-pr`, in that order. Why: an absent key means the caller applies its default (spec D5).
   - Invoke the skills in the order listed, each in the main thread. When one stops or fails, stop and report; do not run the next.

## Red Flags

| Thought | Reality |
|---|---|
| "It's just a small app" | Greenfield is doc work. Brainstorm it. |
| "I'll skip the review this once" | Both reviewers run every time, in one message. |
| "The human said continue earlier" | Only approval after the gate report counts. |
