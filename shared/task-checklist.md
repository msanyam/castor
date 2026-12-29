# Task checklist

Record which tasks a PR covers, so each PR of an initiative shows what is done and what is pending. You read the task list and write a record file. Why: real task files differ (sections, sub-tasks, embedded step checklists), so a parser would mis-list them.

- **When unsure, add nothing.** Why: a wrong tick is worse than no list.
- Run `pr-checklist` and `base-branch` by their full path in the folder that holds this file. Why: a file opened with Read gets no `${CLAUDE_PLUGIN_ROOT}` substitution.
- Keep the shell in the repo; never `cd` into that folder. Why: the scripts act on the repo they run in, so from another one they edit the wrong PR.
- Never edit the checklist yourself; only `pr-checklist` does. Why: it regenerates the list from the record, so hand edits are overwritten.

## When

- **After `castor:share-pr` creates or updates a PR:** that PR. Why: the checklist lives in the PR body, so the PR must exist first.
- **"Add the task checklist" or "refresh the task checklist":** the PR number or URL the human gives, else the branch's PR, else ask. Why: after a merge the human is often on the base branch, which has no PR.
- An add or refresh runs in this thread, not a background agent. It skips `castor:share-pr` sections 1-5 and "Not done", and pushes nothing. Why: it may have to ask which PR, the PR may need no edit, and nobody asked for a push.
- **A given URL** must start with `<repo url>/pull/`, where `gh repo view --json url -q .url` prints `<repo url>`. Otherwise stop and say so. Why: the script takes only a number, so it would edit the same-numbered PR here.

On every path, look the PR up, by its number after a create or update. Why: **Source** needs `isCrossRepository` and `author`, and an updated PR can be from a fork.

```bash
gh pr view [<number or URL>] --json number,body,isCrossRepository,author
```

With no argument, `no pull requests found` means ask for the PR. On any other failure, report it and stop. Why: an auth or network failure is not "no PR".

Read the record from the body as it was before this run rewrote it: after an update, the body `castor:share-pr` read before its edit. Why: a rewrite can lose the checklist block, and the record with it. That is the saved record; the block is lost when the PR's current body no longer holds it.

## Source

First match wins:

1. **The record in this PR's body:** the `<!-- castor-tasks {json} -->` line between `<!-- castor-tasks:start -->` and `<!-- castor-tasks:end -->`. Keep its `initiative`. Why: an update keeps its initiative.
   - All three count only as whole lines outside code fences. Why: a body that quotes the format has no checklist.
   - On a fork PR whose author is not the `gh` user (`gh api user -q .login`), do not read the record: run `pr-checklist sync <pr>` with no file and report what it prints. Why: in a public repo, a copied record could write its titles into every PR of the initiative.
2. **A tracked initiative task file** this branch's work belongs to, for example `docs/projects/<name>/tasks.md`, or one the repo's `CLAUDE.md` names.
3. **The castor plan** in `docs/castor/plans/` that this work was built from, only when this PR covers part of it. Why: a plan that ships as one PR is not an initiative.
4. **Otherwise** add nothing and say so in one line.

Name an initiative only when the PR's commits and diff clearly do one of its tasks. Why: a wrong tick is worse than no list.

## Tasks and IDs

`initiative` is the repo-relative path of the task file or plan. Why: sibling PRs are found by searching for this path.

- **Task file:** take the initiative's own task list, sub-tasks included, not step checklists of plans embedded in the file. Why: the checklist shows the initiative's tasks.
- **Plan:** take its slices (`Slice n`), or its tasks (`Task n`) when it has no slices. Set no `done` flags. Why: plan boxes are scratch state.
- **IDs** come from the file (`T2`, `1.1`, `Slice 2`, `Task 3`). An item with no ID uses its title. Never number items by position. Why: an inserted task would shift every later number and tick the wrong task.

For a task file, take the list, ticks included, from `origin/<base>`, and add, unticked, the tasks this PR covers or partly covers that the base lacks. Why: with parallel PRs an older branch would otherwise drop a newer task from every PR's list. Take those added tasks from the checkout, or from `gh pr diff <n>` when the checkout lacks them. Why: the checkout may be on another branch, and a covered task left out cannot be named in the record. A task is `done` only when its box is ticked there. Why: a tick on the feature branch is not merged yet.

```bash
<this folder>/base-branch
git fetch origin <base>
git show 'origin/<base>:<task file>'
```

Single-quote the task-file path in every shell command. A path from a PR body that holds a quote, backtick, `$`, `\`, `<`, `>` or a line break: stop and report it, and run nothing with it. Why: it is editable text and would run on this machine.

- `base-branch` fails: show its error, say to set `base_branch` in `.claude/castor.yaml` or run `git remote set-head origin -a`, and add nothing. Why: a guessed base reads ticks from the wrong branch.
- The fetch fails: report it and add nothing. Why: a stale base gives wrong ticks.
- `git show` says the path is not in `origin/<base>`: read the list from the checkout, every task `done: false`. Why: nothing is ticked on the base yet.
- Any other `git show` failure: report it and add nothing. Why: a wrong tick is worse than no list.

When the block is lost, include the saved record line in the report of any of these failures. Why: the saved record exists only in this run, so it would be gone afterwards.

## Covers and partial

`covers` lists the tasks this PR finishes; `partial` lists the tasks it only starts. Why: a merged PR ticks its `covers`, never its `partial`.

- Judge both from the PR's diff, `gh pr diff <n>`. Why: add and refresh skip the push steps, and the checkout may be on another branch.
- When unsure a task is finished, put it in `partial`. Why: a wrong tick is worse than no list.

With a stored record, change `covers` and `partial` only when new commits changed the scope. Why: a routine update must not rewrite every sibling PR.

In the record file:

- **The PR's current body still holds the block and the scope is unchanged:** omit both keys, so the script keeps the stored entries and matches them to the list. Why: matching is then written once, in the script.
- **No record, or a changed scope:** name them by task ID. Why: with no record the script has none to keep and exits 2, and after a scope change the stored ones are wrong.
- **The block is lost:** put the saved `covers` and `partial` entries into the record file unchanged, as `{id, title}` objects. Why: the script matches them to the list, and matching by hand can disagree with it.
  - The one change: add `"shared": true` to an entry whose title the saved record's `tasks` hold more than once. Why: the script no longer has that task list, so it cannot see that the title is ambiguous, and would tick a task nobody did.

## Run

Sync with no file only when the task source cannot be read (neither at `origin/<base>` nor in the checkout), the scope is unchanged and the PR's current body still holds the block. It uses the newest stored list. Why: a record file built from an older stored list can replace a newer list from a sibling PR. The fork rule under **Source** is the one other sync with no file.

```bash
<this folder>/pr-checklist sync <pr-number>
```

Otherwise:

1. Build `tasks` from the task source, re-read as **Tasks and IDs** says. Why: a box ticked on the base since the last list would otherwise never show. When the source cannot be read, take the saved record's `tasks`; if the block is lost too and the scope is unchanged, write the saved record as the file, its `covers` and `partial` unchanged. Why: a sync with no file and no block reports no checklist and loses the record.
2. Run `mktemp -d`, then write `<dir>/record.json` with the Write tool. Why: titles are file text, which a shell command can corrupt or run.

   ```json
   {"initiative": "docs/projects/<name>/tasks.md",
    "tasks": [{"id": "Slice 1", "title": "CSV writer", "done": false}],
    "covers": ["Slice 1"],
    "partial": []}
   ```

   Omit `covers` and `partial` when **Covers and partial** says to.

   The script rejects the file, and edits nothing, unless:
   - `initiative` is a non-empty, repo-relative path: no leading `/`; no `"`, `'`, backtick, `$`, `\`, `<`, `>` or control character; no empty, `.` or `..` segment. Why: the path goes from an editable PR body into a shell command, and a second spelling of it would start a second initiative.
   - `tasks` is non-empty, each `title` is non-empty, and each `id` is non-empty and unique. `done` is optional and defaults to false.
   - Every `covers` and `partial` item is an ID in `tasks` or a saved `{id, title}` object with non-empty strings, no ID string is in both, and at least one of the two is non-empty. Or both keys are absent and the PR's trusted stored record has the same `initiative`. Why: a saved entry may not be in `tasks`, so the script matches it, or adds it.
3. Sync, as its own Bash call. Why: chained with the cleanup, the call returns `rmdir`'s status, so a failed sync reads as success.

   ```bash
   <this folder>/pr-checklist sync <pr-number> <dir>/record.json
   ```

   Then, in a second call, remove the file and its folder whatever the exit code. One exception: when the block is lost and the sync exits non-zero or skips the PR, keep `record.json`, and include the saved record line verbatim in the report, until a sync writes the block back. Why: this run holds the only copy.

   ```bash
   rm <dir>/record.json
   rmdir <dir>
   ```

Exit codes, with or without a file:

- **0:** done, skips included.
- **1:** a `gh`, `git` or base-branch failure. Do not revert or block the PR. Some PRs may already be updated, so report the printed lines. Why: a checklist failure never undoes or blocks the PR.
- **2:** bad arguments or record file. Report it; nothing was edited.

## Report

- The PRs updated, unchanged, skipped (with the reason) and failed, and `no checklist on #<pr>`, as the script printed them. Why: a skipped or failed PR keeps a stale list.
- With nothing to add, say "no checklist" in one line.
- A subagent puts this, in one line, in the result it returns. Why: the main thread reads only that.
