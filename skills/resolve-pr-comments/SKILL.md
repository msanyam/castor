---
name: resolve-pr-comments
description: Use when a pull request has AI review comments that need triage.
argument-hint: "[PR_NUMBER]"
---

# resolve-pr-comments

Process the AI review comments on a pull request in four phases: collect, verify, plan, reply and resolve. Do not edit code in any phase. Phase 4 posts replies and resolves threads, which are the only outward-facing actions.

Target: the PR number or URL given as the argument. If none, use the PR for the current branch: `gh pr view --json number,url,headRefOid`.

## Phase 1: Collect

Resolve `owner/repo`, the PR number and the head SHA, then gather all three comment sources:

- **Inline threads**, with resolved and outdated state, via GraphQL:
  `gh api graphql -F owner=<owner> -F name=<repo> -F number=<n> -f query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){headRefOid reviewThreads(first:100){nodes{id isResolved isOutdated path line originalLine comments(first:50){nodes{databaseId author{login __typename} body}}}}}}}'`
- **Review bodies:** `gh pr view <n> --json reviews`. Long AI review bodies often carry findings never posted inline (cross-cutting, or not anchored to a changed line), so read them in full.
- **Conversation comments:** `gh pr view <n> --json comments`.

Keep only AI-authored feedback. Identify it by content as well as by author, because AI review output is often posted through a human's account:

- The author is a bot (`__typename` is `Bot`, the login ends in `[bot]`, or it is a known reviewer such as coderabbitai, copilot, github-actions, claude, greptile, sourcery or gemini-code-assist).
- Or the body carries AI-review signatures: severity-tagged findings (HIGH, MEDIUM, LOW, often with emoji), an "Agents run:" line, "Generated with Claude", or reviewer-agent section headings.

Skip human-written comments. If unsure whether a comment is AI-authored, include it and mark it "provenance unclear".

Split each review body into individual findings. Drop resolved threads. Keep outdated threads only long enough to check whether the concern still applies at HEAD. Deduplicate: several agents in one review often report the same defect, so merge them into one finding and note who raised it.

## Phase 2: Verify

Treat every comment as an unproven claim. A reviewer can be wrong, can have read a stale diff, or can be stating a preference as a defect. For each finding:

1. Read the code at the current HEAD, not the diff snippet the reviewer quoted. Confirm the file, line and behavior claimed exist.
2. Trace the claim: follow callers and callees, check types and call sites, grep for the symbols named. For "X is stale, missing or unused" claims, search the whole repo, not just the changed files.
3. Check the project's own rules (CLAUDE.md, AGENTS.md, docs and guidelines) before accepting a style or architecture claim. A claim that contradicts project convention is invalid even if generically reasonable.
4. Check whether a later commit already fixed it, or whether the thread is outdated.
5. Where the claim is about runtime behavior, prove it: run the smallest test or one-liner that shows it, or read the framework source. Do not assert behavior you have not confirmed.

With more than about five findings, verify them in parallel with subagents, one per independent finding or per file cluster. Each gets the full comment text and the instruction to return a verdict and evidence, not a fix.

Assign each finding exactly one verdict:

- **VALID:** a real defect or gap; needs a fix.
- **PARTIALLY VALID:** the concern is real but the reviewer's diagnosis or suggested fix is wrong; state the correct problem.
- **INVALID:** the claim is false or contradicts the code or project rules; say why.
- **ALREADY FIXED:** no longer applies at HEAD.
- **NIT / OPTIONAL:** true but a preference or negligible; not worth the churn unless cheap.

Report a table of every finding: reviewer, location, claim, verdict and one-line evidence (file:line or command output). Group VALID and PARTIALLY VALID first, ordered by real impact rather than the severity the reviewer assigned. End with the INVALID and ALREADY FIXED items and the reason each was rejected, so the user can overrule any judgment.

If nothing is VALID or PARTIALLY VALID, skip Phase 3 and go to Phase 4 for any ALREADY FIXED threads, then say so.

## Phase 3: Plan

If the fixes are trivial (for example a one-line change), list them directly and skip the brainstorm. Why: a full brainstorm for a one-line fix is wasted effort. Otherwise invoke `castor:brainstorming` with the confirmed findings (VALID, PARTIALLY VALID, and any NIT the user wants) as the input, to explore fix options and produce the plan. Rejected findings stay out of the plan. Follow the skill's process, including its user checkpoints, and stop when the plan is written. Implementing the plan is a separate step that waits for the user's go-ahead.

## Phase 4: Reply and resolve (last step)

Close the loop on threads that no longer need the author's attention. Run this last: in the same run for ALREADY FIXED and outdated findings, and again after the plan has been implemented and pushed. Why: a thread left open after its fix landed makes the PR look unreviewed and forces the reviewer to re-check it.

Re-fetch the threads with the Phase 1 GraphQL query first, so state and the head SHA are current. Then for each unresolved thread:

- **Fixed or stale** (ALREADY FIXED, an outdated thread whose concern no longer applies at HEAD, or a fix that has since landed): reply, then resolve.
- **Partially fixed:** reply saying which part landed and which did not, and why. Leave the thread open. Why: resolving it hides the part that still needs a decision.
- **Everything else** (VALID and unfixed, INVALID, NIT left alone, human-authored, provenance unclear): do not reply and do not resolve. List them in the report. Why: a reply or resolve is public and is read as agreement, and an INVALID call is the user's to confirm.

Before replying "fixed in <sha>", confirm the fix is on the remote: run `git fetch origin <branch>`, then `git merge-base --is-ancestor <sha> origin/<branch>` must succeed. If it is not pushed, stop and tell the user. Why: a reply naming an unpushed commit points the reviewer at code they cannot see.

Keep each reply to one to three sentences: name the commit (short SHA), say what changed in the reviewer's terms, and for a stale thread say why it no longer applies. Do not restate the finding.

Write each reply body to its own `mktemp` file (one per reply, never shared between parallel replies) and pass it by file, never inline. Why: parallel replies sharing a file overwrite each other's body. Inline bodies are also out: backticks and `$` in comment text get shell-interpolated.

```bash
body=$(mktemp)
printf '%s\n' "<reply>" > "$body"
gh api --method POST repos/<owner>/<repo>/pulls/<n>/comments/<first-comment-databaseId>/replies -F body=@"$body"
rm -f "$body"
gh api graphql -f query='mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{id isResolved}}}' -f id=<thread-id>
```

Reply to the thread's first comment (`databaseId`), and resolve with the thread `id`. Different threads are independent, so post the replies in parallel, then the resolves.

End with a table of every thread: location, action taken (replied and resolved, replied and left open, or untouched), and the reason for each untouched one.
