# castor

Claude Code plugin for building features in existing codebases: a brainstorm, plan, TDD, debug, and review workflow, plus git maintenance skills for the team.

## Skills

**Git maintenance** (user-invoked only; start with `--dry-run` to see the report without changing anything):

| Command | What it does |
|---|---|
| `/castor:git-worktree-cleanup [--dry-run] [--all]` | Finds merged, orphaned, and stale git worktrees (including Conductor workspaces), reports disk usage, and removes only what is provably safe after one confirmation. |
| `/castor:git-branch-cleanup [--dry-run] [--local] [--remote]` | Finds local and remote branches whose exact tip is merged (including squash merges), and deletes them after separate local and remote confirmations. |

**Workflow skills** (absorbed from superpowers): invoked as `castor:<name>` and auto-triggered by the SessionStart bootstrap.

| Skill | When it applies |
|---|---|
| `castor:implement-feature` | Before any code change (a feature, a fix, or a refactor): sizes the task and routes it. |
| `castor:spec-review` | A spec, plan, or design doc needs an independent review, on its own or against its implementation. |
| `castor:brainstorming` | Before any creative work: turn an idea into a design. |
| `castor:writing-plans` | A spec exists and a multi-step task needs a plan. |
| `castor:subagent-driven-development` | Execute a plan with independent tasks via subagents. |
| `castor:test-driven-development` | Any feature or bugfix, before writing implementation code. |
| `castor:systematic-debugging` | Any bug, test failure, or unexpected behavior. |
| `castor:verification-before-completion` | Before claiming work is done, fixed, or passing. |
| `castor:requesting-code-review` | After completing tasks or major features. |
| `castor:receiving-code-review` | Before acting on review feedback. |
| `castor:using-git-worktrees` | Feature work that needs isolation from the current workspace. |
| `castor:finishing-a-development-branch` | Implementation is done; decide how to integrate. |
| `castor:writing-skills` | Creating or editing skills. |
| `castor:using-castor` | The bootstrap that teaches the session to find and use skills. |
| `castor:castor-init` | A repo has no `.claude/castor.yaml` yet, or you want to create or regenerate it. |
| `castor:commit` | Commit changes only; it does not push or open a PR. |
| `castor:share-pr` | The work is done and you want a pull request opened or refreshed for the current branch; it does not commit. For work split across several PRs, it also keeps a task checklist in the PR body; after merges, ask "refresh the task checklist" to update the ticks. |
| `castor:commit-and-share-pr` | `/castor:commit-and-share-pr`: commit, then open or refresh the pull request. It runs the two skills above, stops if the commit fails, and never merges. |
| `castor:worktree` | `/castor:worktree`: create a project worktree under `.worktrees/` seeded with the gitignored files and dependencies named in `.claude/castor.yaml`, or re-seed one. |
| `castor:code-review` | `/castor:code-review`: a local review of the current checkout's changes against the base branch, printed in the terminal. |
| `castor:pr-review` | `/castor:pr-review <PR_NUMBER>`: review a GitHub pull request and post one formal review with inline comments. |
| `castor:resolve-pr-comments` | A pull request has AI review comments that need triage. |
| `castor:improve-agents` | `/castor:improve-agents`: turn human feedback on agent-written work into small, evidence-backed edits to the repo's agents, skills and guidelines, then open a draft PR after you approve the push. |

**Agents** (dispatched by the skills above, not invoked directly; the exception is `stale-cleaner`, which no skill dispatches, so you ask for it):

| Agent | What it does |
|---|---|
| `spec-reviewer` | Reviews a spec or plan, alone or against its implementation, and cuts the work to the least code that satisfies it. |
| `lld-reviewer` | Reviews a plan's low-level design (file tree, call stacks, contracts, slices) before code is written. |
| `code-reviewer` | Fully reviews a change before merge: picks reviewers for the diff, runs them in parallel and returns merged findings (`local` or `pr=<n>`). |
| `code-writer` | Writes implementation code from a spec and frozen contracts, in parallel with the tests that check it. |
| `test-writer` | Writes unit tests from a behavior spec, in parallel with the code that satisfies it. |
| `lld-writer` | Writes a low-level design (file tree, call stacks, contracts, slices) before code exists, or maps one from existing code. |
| `hld-writer` | Writes a one-screen high-level design (problem, goals, architecture diagram), before code exists or from existing code. |
| `work-manager` | Builds one slice of an approved plan: sizes it, runs the test-writer and writer pairs in parallel, reviews each task and returns a slice report. |
| `agents-improver` | Turns human feedback on agent-written work into small, evidence-backed rule edits in a worktree; it never commits or pushes. |
| `stale-cleaner` | Reports stale worktrees, branches and Conductor workspaces in one repo with the evidence for each, then removes only the ids you name. |
| `chore-runner` | Makes a commit, or opens or updates a pull request, in the background from a brief and returns a short status; it never edits source files. |

## Stale cleaner

Ask the session to run the `castor:stale-cleaner` agent on a repo. It takes two runs, because the agent cannot ask you itself: the session shows you the report and passes back the ids you picked.

1. Report. It deletes nothing (it does fetch from `origin`).

   ```text
   mode=report [repo=<absolute path>] [days=<n>]
   ```

2. Clean. It scans again and acts only on listed ids that are still candidates. There is no "all".

   ```text
   mode=clean [repo=<absolute path>] [days=<n>]
   targets:
   branch:<name>@<sha>
   worktree:<path>@<sha>
   ```

Copy the ids from the report. Each carries the commit you saw, so a branch or worktree that has moved since is skipped. To delete a branch that is checked out in a worktree, list the worktree's id too. One run covers one repo; `days` defaults to 30.

A Conductor workspace is archived through Conductor's tools, not removed with git. Where the agent recognises a workspace but cannot check its chats, it lists it for you to archive yourself. If Conductor's tools are there but listing its repositories or workspaces fails, a clean run removes no worktree at all, so their branches are skipped too.

It needs git 2.38 or later and `jq`. `gh` and `lsof` are optional, and the report warns about what it could not check without them.

**Agent or cleanup skills?** Use the agent when a model or another agent has to run the cleanup, when you have Conductor workspaces to archive, or when you want more evidence (closed PRs, age, squash merges without `gh`) and more checks (stashes, running chats, processes, ignored files). Use `git-branch-cleanup` for remote branches, which the agent never touches, and either skill when you want to run the cleanup yourself and confirm it in the same session.

### What it may delete

A branch is a candidate with at least one of these and no blocker:

| Evidence | Meaning |
|---|---|
| `merged` | the tip is in the base branch but not on its first-parent line |
| `squash-merged` | the branch changed something, and merging it into the base now changes nothing |
| `pr-merged` | a merged PR from this branch name (or its upstream's) has a head that is the tip or contains it |
| `pr-closed` | the same for a PR closed **without merging** |
| `upstream-gone` | its upstream branch no longer exists on `origin` |
| `idle` | no commit, reflog entry or Conductor chat activity for `days` days. Idle is not the same as finished |

For `upstream-gone` and `idle`, every commit must also be in the base or on a branch that `origin` has now. `pr-merged`, `pr-closed` and `squash-merged` waive that, so deleting the branch can drop commits that are on no branch. A clean run prints a `git -C <repo> branch <name> <sha>` line that brings them back until git collects them; the report before it prints none.

A branch is kept when it is the base branch or has a protected name (`main`, `develop`, `release/*` and the like, or protected on GitHub), is checked out in the current, main or a kept worktree, has a stash or an open PR, or is being rebased or bisected.

A worktree takes its branch's evidence and blockers. It is also kept when it is locked, under a day old, in use (a process inside it, or a running or waiting Conductor chat), in the middle of a merge or similar operation, or holds anything that would be lost with it: uncommitted or untracked files, hidden edits, a nested repository or submodule data, refs of its own, or ignored files found nowhere else. A check that fails keeps the item, but these only warn: a missing `gh` or `lsof`, an `origin` that is not on github.com, a failed closed-PR listing and a `gh` listing that reached its limit.

A detached worktree is judged on its HEAD: its evidence is `merged` or `idle`, and every commit must be in the base or on a branch `origin` has. A worktree entry whose directory is gone (`orphan`) is a candidate unless it is locked, holds staged changes or an operation in progress, holds submodule git data or refs of its own, has a detached HEAD saved nowhere else, or a check on it fails.

These ignored files do **not** keep a worktree and are deleted with it: everything in `.context/tmp/`, and, outside `.context/`, symlinks, files identical to the main checkout's copy, `.DS_Store`, dependency and cache folders such as `node_modules` and `.venv`, and `target`, `dist`, `build` or `coverage` folders at the worktree root or beside a project file. Anything else ignored under `.context/` keeps the worktree.

The nested-repository check does not look inside those dependency, cache and build folders either, and their ignored files are skipped. A clone there, unpushed commits included, is deleted with the worktree.

### Known limits

- Without `gh`, open PRs and GitHub branch protection are not checked. Without `lsof`, running processes are not checked. An `origin` that is not on github.com, a failed closed-PR listing and a listing at its limit leave gaps too. All of these only add a warning, so read the warnings before you approve.
- When `origin` is a github.com URL and `gh` is installed, a failed open-PR or protected-branch listing keeps every branch. When `lsof` is installed but reports no process, every linked worktree is kept.
- A github.com URL is `https://github.com/...` (with or without a user name), `git@github.com:...` or `ssh://git@github.com/...`. An SSH host alias is treated as non-GitHub, so a failed listing there only warns.
- In a fork `gh` answers for `upstream`, so with a second remote or a `gh-resolved` setting, open PRs and protected branches are listed for `origin` as well.
- A missing worktree directory under `/Volumes`, `/mnt`, `/media` or `/run/media` whose mount point is gone too is kept. A mount point that stays as an empty folder cannot be told apart from a deleted directory, so a worktree on an unmounted disk can read as an orphan.
- Right before each removal it re-checks only the commit, `git status` and, for Conductor, running chats. Everything else is as of the scan at the start of the clean run.
- A branch merged by fast-forward with no PR is reported only once idle.
- With `core.logAllRefUpdates` off, a new branch on an old commit can read as idle.
- Without `gh`, a squash merge is missed once the base changes the same lines again. Squash detection also keeps a branch whenever it is unsure, for example when a merge attribute applies.
- When any tracked `.gitattributes` is not a readable file on disk (a sparse checkout, for example), squash-merge detection is off for the whole repo, and a `git:` warning says so.
- Commits count as pushed only when `origin` has them. If it cannot be reached, none do.
- If `origin` cannot be reached or fetched from, branches are compared with the local base branch, or with the last fetched `origin/<base>` when there is no local one, and a warning says which.
- The process check misses an editor that keeps no process inside the worktree, and an idle chat from a tool other than Conductor is invisible.
- Commits reachable only through a removed worktree's or branch's reflog are not detected.
- With no Conductor tools, only a workspace under `/conductor/workspaces/` is recognised: one in a moved Conductor folder looks like a plain worktree and gets a git removal command.
- If Conductor's "Delete branch on archive" setting is on, archiving deletes the branch too. The agent cannot read the setting.

**Commit subjects and PR titles** follow [gitmoji](https://gitmoji.dev), for example `[client] :sparkles: add credit balance indicator to header`. A repo's written rules win: a commit-lint config, `.claude/castor/commit.md`, `CLAUDE.md`, `AGENTS.md` or `CONTRIBUTING.md` that states a format. Without one it is gitmoji, whatever past commits look like. The rules are in [commit-message.md](skills/commit/references/commit-message.md) and the emoji list in [shared/gitmoji.md](shared/gitmoji.md).

**Checks:** `castor:commit`, `castor:share-pr` and `castor:finishing-a-development-branch` run no tests or lint to gate a commit, push or merge. The repo's git hooks decide what runs and when, so a repo without hooks gets no local check there. The build skills still run tests while they work. A `verify:` key left in `.claude/castor.yaml` is ignored.

**Diagnosis:** `/castor:diagnose-castor` explains why a castor session went wrong (repeated work, ignored plans, a skill that did not fire, cost) and can build a bug report for the maintainers.

If superpowers is installed, disable it: both plugins inject the same bootstrap. See [docs/migration.md](docs/migration.md) for the steps to move over.

## Install

Pick a scope. The plugin is identical in all three; scope only decides who gets it.

| Scope | Who gets it | Where it is recorded |
|---|---|---|
| `user` | You, in every project | `~/.claude/settings.json` |
| `project` | Everyone who clones a repo, prompted to install on trust | `.claude/settings.json` (commit it) |
| `local` | You, in one project only | `.claude/settings.local.json` (gitignored) |

### Globally (all your projects)

```bash
claude plugin marketplace add msanyam/castor
claude plugin install castor@castor --scope user
```

Or inside a session: `/plugin marketplace add msanyam/castor`, then `/plugin install castor@castor`.

### Locally (one project, just you)

Run from inside that project:

```bash
claude plugin marketplace add msanyam/castor
claude plugin install castor@castor --scope local
```

### For a whole team's repo (shared, committed)

```bash
claude plugin marketplace add msanyam/castor
claude plugin install castor@castor --scope project
```

Commit the resulting `.claude/settings.json`, and check it contains both entries below; add `extraKnownMarketplaces` by hand if it is missing. Teammates are then prompted to install the plugin the first time they open the repo in Claude Code and trust it.

```json
{
  "extraKnownMarketplaces": {
    "castor": { "source": { "source": "github", "repo": "msanyam/castor" } }
  },
  "enabledPlugins": { "castor@castor": true }
}
```

Restart Claude Code after installing, then type `/castor:` to see the commands.

### Update and remove

```bash
claude plugin marketplace update castor
claude plugin update castor@castor
claude plugin uninstall castor@castor --scope <user|project|local>
```

## Develop

Load the plugin straight from a checkout, without installing:

```bash
claude --plugin-dir /path/to/castor
claude plugin validate /path/to/castor
```

Layout:

```
.claude-plugin/plugin.json        plugin manifest (name = command prefix)
.claude-plugin/marketplace.json   makes this repo installable as a marketplace
skills/<name>/SKILL.md            one directory per skill
agents/<name>.md                  one file per agent
shared/                           files read by more than one skill or agent (manifest reader, rubrics, gitmoji list),
                                  and the stale cleaner's scan script and verdict rules
```

Contributor rules, upstream merge steps, and tests are in `AGENTS.md`.

To release, bump `version` in both `plugin.json` and `marketplace.json` (`claude plugin tag` checks they agree). Users only receive updates when the version changes.

## Safety model

- Nothing is deleted without a confirmation that lists the exact items. For `stale-cleaner`, naming ids in a clean run is that confirmation, so whoever writes the `targets:` list is approving. One exception: with Conductor's "Delete branch on archive" setting on, archiving a workspace also deletes its branch, named or not.
- Worktrees are removed without `--force`. The two cleanup skills delete a branch only when its exact tip is proven merged. `stale-cleaner` also accepts a closed PR, a deleted upstream, idleness or a squash merge found without GitHub: see [What it may delete](#what-it-may-delete).
- Remote deletes need their own confirmation and cover only your own branches. `stale-cleaner` deletes no remote branch.
- If your permission rules deny a delete (for example `git branch -d`), the skill or agent stops that delete and prints the commands for you to run instead of working around the denial. `stale-cleaner` runs `git -C <repo> branch -D` and `git -C <repo> worktree remove`, and archives through Conductor's `ArchiveWorkspaces` tool, so a rule meant to stop it has to match those.

Includes content from [superpowers](https://github.com/obra/superpowers) by Jesse Vincent, MIT; see LICENSE. The emoji list is from [gitmoji](https://gitmoji.dev) by Carlos Cuesta, MIT; see [shared/gitmoji.LICENSE](shared/gitmoji.LICENSE). The stale cleaner borrows techniques, not code: the squash-merge test, the minimum worktree age and keeping an orphan with staged work follow [worktrunk](https://github.com/max-sixty/worktrunk); counting a tip anywhere in a PR's commits and always keeping an open PR follow [gh-poi](https://github.com/seachicken/gh-poi).
