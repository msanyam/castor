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

Implement, run `castor:verification-before-completion`, then stop. No spec, no plan, no reviewers. Why: the old skills are the baseline until their replacements pass evals, and `work-manager` does not exist yet.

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
   - Its own call to `castor:writing-plans` happens right after the spec, carries the step 2 overrides, and is the only `writing-plans` load.

   Do not pause between the spec and the plan.
2. **`castor:writing-plans`**, told up front that the execution method is subagent-driven. Why: the human fixed the method, and the skill skips its execution-mode question when a method is supplied. Overrides:
   - The "Please review the plan" pause folds into the gate.
   - Drop the Commit steps in its task template.
   - The plan opens with an LLD: a file-tree diff and one call-stack tree per entry point. Why: a human checks a tree in minutes.
   - Group tasks into vertical slices. Slice 1 is a tracer through every layer. Each slice has at most about 300 production lines, a header stating production and test counts, and a Try-it. Each stub names the slice that removes it. Why: a slice confined to one layer can't be tried until the last one lands; a human reviews 100-200 lines of new design at a time; a stub that no slice owns ships.
   - Every rule carries its why. Why: a bare rule can only be obeyed or broken; a rule with its reason can be applied to a case it didn't name.
3. **Reviews.** In one message, dispatch `castor:spec-reviewer` and `castor:lld-reviewer`, both in the foreground.
   - `spec-reviewer` prompt: the absolute spec path, the absolute plan path, and `review both`. The agent reads CLAUDE.md itself.
   - `lld-reviewer` prompt: the absolute plan path.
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
5. **After approval**, invoke `castor:subagent-driven-development` on the plan. Why: the flow works end to end now, and the old skills are the baseline until their replacements pass evals.

Commit behavior is left to the repo's CLAUDE.md and to the skills invoked. Why: CLAUDE.md outranks base defaults.

## Red Flags

| Thought | Reality |
|---|---|
| "It's just a small app" | Greenfield is doc work. Brainstorm it. |
| "I'll skip the review this once" | Both reviewers run every time, in one message. |
| "The human said continue earlier" | Only approval after the gate report counts. |
