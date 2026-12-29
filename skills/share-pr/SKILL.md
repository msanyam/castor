---
name: share-pr
description: Use when the work is done and the human wants a pull request, to open one or to refresh an existing one for the current branch. Prefer it over finishing-a-development-branch for that; finishing-a-development-branch stays the route for merge, keep or discard choices. Does NOT commit; castor:commit-and-share-pr does both. Also does PR task checklists.
---

# share-pr

One skill for pull requests. It creates a draft PR when the branch has none, and updates the PR when it has one. It never commits: commits come from `castor:commit`.

Prefer this skill when the work is done and the human wants a PR. `finishing-a-development-branch` stays the route when the human wants to choose between merge, keep or discard. Why: the `triggering-finishing-a-development-branch` sentinel must still route there.

**Not done until `gh pr create` or `gh pr edit` has run and succeeded.** If `gh` fails, report its error and stop. Why: the source skill found that writing the design text has zero effect on the PR by itself.

## Run it in the background

In the main thread, read `${CLAUDE_PLUGIN_ROOT}/shared/background-chore.md` and follow it instead of the steps below. Run the steps here when this thread is `castor:chore-runner`, there is no `Agent` tool, or the user asks for it here. Why: the main thread should spend only a few lines on a chore.

## 1. Preconditions

Run in parallel:

```bash
git branch --show-current
git status --porcelain
${CLAUDE_PLUGIN_ROOT}/shared/base-branch
```

- **Base.** Use the branch name `shared/base-branch` printed. On a non-zero exit, show its stderr, tell the human to set `base_branch` in `.claude/castor.yaml` or run `git remote set-head origin -a`, then ask which branch the PR targets. Why: a guessed base opens a PR against the wrong branch. Why: the script's own "pass a base explicitly" advice is unusable in a skill that takes no argument.
- **Stop on the base branch.** If the current branch is the base, stop and ask for a feature branch.
- **Stop on a dirty tree.** Tell the human to run `castor:commit` first.
- **Stop when nothing is ahead.** Run `git rev-parse --verify origin/<base>` first. On a non-zero exit, stop and show its stderr: the base was never fetched. Then run `git rev-list --count origin/<base>..HEAD` and stop only when it prints 0. Why: git's error on a missing ref leaves stdout empty, which reads as "nothing ahead".

## 2. Detect an existing PR and choose the path

```bash
gh pr view --json number,title,body,state,url,baseRefName,headRefOid
```

- **A non-zero exit.** If stderr contains `no pull requests found`, there is no PR: **create**. Any other non-zero exit: stop and show gh's stderr. Why: an auth or network failure read as "no PR" opens a duplicate PR.
- No PR, or a CLOSED or MERGED one: **create**. Why: the source skill found a closed or merged PR is not usable for the branch.
- An OPEN PR: **update**. Keep its `baseRefName` as the base, and record `headRefOid` now as `prev`, before any push. Why: after the push the remote head is the local head, so a range from it is empty and the body would never update.

For an update, pick the path now:

- **Incremental**, the default, when the body holds all of `## Summary`, `## Goals`, `## Architecture`, `## LLD` and `## Test plan`, and `prev` is an ancestor of `HEAD` (`git merge-base --is-ancestor <prev> HEAD`). Why: the source skill found that rebuilding the body from the full history on every update costs the whole diff read and adds nothing the body lacks.
- **Full refresh** when a section is missing, `prev` is not an ancestor (the branch was rewritten), the body looks unrelated to the branch, or the human asks for a rewrite. Why: a PR opened before the LLD existed would otherwise never get one.

## 3. Push, and write the body parts, together

Issue these in one message. Why: the push is the slowest call, and the writers only need the diff, so they run during it.

1. **Push** in the background: `git push -u origin HEAD`.
2. **Create and full refresh only:**
   - `Agent castor:lld-writer "mode=map range=origin/<base>...HEAD"`
   - `Agent castor:hld-writer "mode=map range=origin/<base>...HEAD"`

   Give each writer only its first prompt line. Why: map mode reads the diff itself.

   On the incremental path launch neither writer. Why: the incremental path amends the existing body directly.

Then wait for everything launched.

- **The push failed.** Stop and report it. Do not call `gh`. Why: the branch is not on the remote, so `gh` would describe the wrong commits.
- **The push was rejected as non-fast-forward.** Report it and stop. Never force-push.
- **A hook rejected the push.** Read every failure before fixing any. Land the fix as a new commit through `castor:commit`, then run this skill again. Why: each retry restarts the hook suite from the first hook.
- **A writer returned BLOCKED, NEEDS_CONTEXT or nothing.** Put `## <Section>: not generated (<writer> failed)` in its place in the body. Do not write that section yourself. On an update, keep the section the PR body already has and report it as not refreshed. Why: a full refresh would otherwise replace a good section on a live PR with a failure line.

## 4. Create

1. Write the title. Read `${CLAUDE_PLUGIN_ROOT}/skills/commit/references/commit-message.md` and follow its format, applied to the branch as a whole. Run its written-rules search as its own command before choosing the format. Why: a trial read that file and never searched, so a rule in `CONTRIBUTING.md` would have been missed. Reuse the commit subject when the branch has one commit and the subject is already in that format. Otherwise, for the gitmoji format, Read all of `${CLAUDE_PLUGIN_ROOT}/shared/gitmoji.md` before picking the emoji.
2. Write the body (see Body).
3. Open it as a draft, directly, without asking for confirmation. A draft unless the human asked for ready for review; then omit `--draft`.

```bash
gh pr create --draft --base <base> --title "$(cat <title-file>)" --body-file <body-file>
```

4. Add the PR's own link to the Summary block, then print the PR URL.

## 5. Update

- **Incremental.** Read `git log --oneline <prev>..HEAD` and `git diff <prev>..HEAD`. Amend the existing body to fold those commits in. Edit only the parts they touched, and keep every section the human wrote.
- **Full refresh.** Replace the whole body from the writers' output, and keep any section the human added.

Keep the title unless the new commits changed the PR's scope enough to make it wrong; write a new one as in section 4 step 1. Do not change the draft or ready state.

```bash
gh pr edit <number> --title "$(cat <title-file>)" --body-file <body-file>
```

Print the PR URL and say the PR was updated.

## Task checklist

After create or update, or alone to add or refresh it, Read `${CLAUDE_PLUGIN_ROOT}/shared/task-checklist.md` and follow it. In a body rewrite, keep `castor-tasks:start` to `castor-tasks:end`. Why: it holds the task record.

## Body

Make one directory with `mktemp -d`, then write the title to `<dir>/title` (`<title-file>`) and the body to `<dir>/body.md` (`<body-file>`) with the Write tool. Why: Write refuses to overwrite a file it has not read, so a file that `mktemp` creates first makes the write fail. If either Write fails, stop, report it and say the branch is already pushed; do not run `gh pr create` or `gh pr edit`. Why: the PR would open or change with a missing title or description. Pass them with `--body-file` and `--title "$(cat <title-file>)"`. After the last `gh` call, success or not, `rm` both files and `rmdir` the directory. Never put the body or the title in a shell argument. Why: the body holds backticks, `$` and code fences from the LLD, and the title comes from commit and diff text, so shell interpolation corrupts them, or runs that text as commands.

Sections, in this order:

```markdown
## Summary

<Why/What block>

## Goals

<hld-writer's Goals, verbatim>

## User stories

<this PR's user stories>

## Architecture

<hld-writer's Architecture, verbatim>

## LLD

<lld-writer's LLD, verbatim>

## Test plan

- [ ] <manual steps a reviewer can do to confirm the behavior>
```

- **Summary block.** Before writing any body, Read `${CLAUDE_PLUGIN_ROOT}/shared/pr-summary.md` and follow it. Why: people copy it into chat.
- **Copy Goals, Architecture and LLD as the writers wrote them.** Do not paraphrase or shorten them. Why: reviewers get the picture first, then the shape of the code.
- **Test plan is manual steps only.** Do not list automated checks or their results. Why: CI and hooks already ran them, so restating them is noise.
- **No AI attribution** in the title or the body.
- **If the body passes 65,536 characters**, trim the LLD, not the HLD. Drop its Contracts first, then shrink each call-stack tree to its entry line, and add one line under `## LLD` naming what was dropped. Why: the host rejects a longer body, and a silent trim reads as a complete LLD.

## Reporting

Report the PR URL, whether it was created or updated, any section marked not generated or kept as not refreshed, and the checklist result. If the diff covers unrelated concerns, flag it instead of bundling it into one description.
