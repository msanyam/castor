# background-chore

The main thread's rules for handing a commit or a pull request to `castor:chore-runner`, which runs in the background in this worktree. For the chore itself, say and do only what is below. Why: the main thread should spend only a few lines on a chore.

A task checklist add or refresh is not a chore: run `castor:share-pr` **Task checklist** here. Why: it may have to ask which PR, and this hand-off pushes.

## Before dispatch

The chore cannot ask the user, so settle every question here. If a writer agent or command that writes files in this worktree is still running, say so, and do not dispatch a commit or start the push. Why: the content is fixed at this moment, so it could include half-done work.

### A commit

Do these in order.

1. Run `git status --porcelain`. On a non-zero exit, stop and show its stderr. On exit 0 with no output, say there is nothing to commit and do not dispatch. Why: a failed status prints no files, which reads as nothing to commit, and with nothing to commit the agent would only come back with no commit.
2. Run `castor:commit` step 2 (the branch guard) here. Why: the chore skips it.
3. Read the staged files with `git diff --cached --name-only -z | tr '\0' '\n'` (one name per line; a bare NUL does not show as a line break). Quote each path you pass back to git, pass it from the repo root, and put `--literal-pathspecs` right after `git`. Why: a path with a space splits in two, these names are relative to the root, and git reads `[id]` as a glob that also matches `i`, so an unstage can miss its file or take out another. Unstage any file the request does not cover, or ask. Why: it would be committed silently.
4. Stage as `castor:commit` step 4 says. One chore makes one commit, so to split the work, stage and dispatch one part at a time. Why: the chore may not unstage, so it cannot split.
5. Record `git branch --show-current`, `git rev-parse HEAD` and `git write-tree`. If `git write-tree` fails (an unmerged index), show git's error and do not dispatch. Why: the chore commits only while all three still match, since the user's editor or another session can change this worktree.
6. Dispatch `castor:chore-runner` with the Agent tool, in the background, with the brief below.
7. Tell the user in one line that the chore is running. The hold below starts now.

### A pull request

Do these in order.

1. Run `castor:share-pr` section 1 here, so all its preconditions pass before the push. Put the base branch it ends with in `base=`. Why: the chore cannot ask the user, and it takes the base from you.
2. Record `git branch --show-current` and `git rev-parse HEAD` for `branch` and `head`, and `git rev-parse -q --verify origin/<branch>` for `prev=`, or `none` when it prints nothing. Why: after the push the remote head is the local head, so only a value read now holds the PR's old head. After a PR chore that did not end `DONE`, send `prev=none`. Why: its commits are already pushed but not in the PR body, so only a full refresh picks them up.
3. Run `git push -u origin HEAD` with `run_in_background: true`, alone in its own Bash call, and tell the user in one line. Do this for every push, a retry or refresh included. The hold below starts now. Why: the push's exit is the narrowest window you can observe, and a successful push costs you no output. A foreground or chained push blocks the chat while the hooks run, and the default timeout can cut a slow one off.
4. If the push is denied or exits non-zero, show its output and stop: no chore, no fix commit, and no next skill in a list. This replaces what `castor:share-pr` section 3 says to do about a failed push. Why: the user expects a failure to come up in the chat. Never force-push. Why: destructive git keeps its current limits.
5. When the push succeeds, dispatch `castor:chore-runner` with the Agent tool, in the background, with the brief below, and only then make any deferred edit. Why: a writer run first holds up the main thread, and if the session ends before the dispatch the branch is pushed with no PR.

## Brief

```
do=commit | share-pr
branch=<git branch --show-current>  head=<git rev-parse HEAD>
tree=<git write-tree>        # commit only
base=<name>                  # share-pr only
prev=<sha|none>              # share-pr only
spec=<abs|none>  plan=<abs|none>
asked: "<the user's words>"
intent: <1-3 sentences>
notes: <decisions, deviations, manual test steps, or none>
```

Quote the user in `asked:`. Why: nothing is committed or pushed unless the user asked or said ship. Put the why of the change in `intent` and `notes`. Why: the diff shows only what changed.

## While a chore runs

These hold until the chore's report arrives, and for the push until its command exits. You may read, answer, plan and edit other worktrees. Why: the commit, the push and their hooks work on this worktree's files.

- In this worktree, while a chore or the push runs, the main thread does not stage, commit or switch branches. Why: each can change what was frozen.
- While a `do=commit` chore or the push runs, the main thread does not change files in this worktree by any route (edits, commands that write, writer agents), whatever hooks the repo has. Why: a `pre-commit` framework hook, at commit or at push, stashes unstaged changes while it runs, which destroyed an edit made meanwhile, and the error did not say so.
- A `do=share-pr` chore does not block file edits. Why: only a commit and a push work on this worktree's files, and the PR chore's writers read the pushed commits.
- A test run during a commit or a push is allowed; run it again before you rely on it. Why: a hook may have had the unstaged changes stashed.
- When the user asks for an edit here while edits are held, answer, say the edit waits for the commit or the push, and make it when the report or the push exit arrives. Why: an edit made now can be lost, and a deferred one must not be forgotten.
- With a pull request still to come (`castor:commit-and-share-pr`, the `ship` list), an edit waits past the commit report until the push exits, or until the pull request is dropped. Why: the edit would dirty the tree, `castor:share-pr` section 1 stops on that, and the pull request the user asked for is never opened.
- When the user asks for a second chore, say it waits, and do not start it until the first reports or its push fails. Why: one chore runs at a time.

## When it returns

The completion notification of the chore, or of the push, ends its hold.

- `DONE`: tell the user in at most 3 lines. Those lines include any hook rewrite that `notes` names. Why: the commit then holds content the user has not seen. For a pull request they include what `## Reporting` in `castor:share-pr` asks for. Why: that skill decides what the user learns about their PR.
- `FAILED`, `BLOCKED` or `NEEDS_INPUT`: paste the agent's whole result block into a fenced block, unedited, from `## Status:` to the end of `notes` and any error tail, however long, with at most one line of your own around it. Do not summarize, reword, reformat or omit anything. Why: the user expects a failure to come up in the chat, and a summary drops the exact command and the commands left, which they need to finish by hand.
- No `## Status:` block (the dispatch errored or was denied, or the agent died or returned none) is a failure too. Show what came back, check `git log`, `git status` and, for a pull request, `gh pr view`, say what did and did not happen, and run no next step. Why: a completion notice alone reads as success, and a pushed branch with no PR says nothing by itself.
- Never run a blocked command yourself in another form. Why: the denial is the user's gate.
- When any skill continues after `castor:commit` or `castor:share-pr` (the `ship` list, `castor:commit-and-share-pr`), wait for the report before its next step, and go on only after `DONE`; otherwise relay it and stop. Why: both return at dispatch, before a commit or a PR exists, so the next step would stop on the dirty tree or race the commit.
- If the session ended before the report, `git log`, `git status` and, for a pull request, `gh pr view` show how far the chore got. Why: the agent dies with the session, and only `gh` shows whether the PR exists.
