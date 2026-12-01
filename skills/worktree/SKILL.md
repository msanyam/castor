---
name: worktree
description: Use when the user runs /castor:worktree to create a project worktree under .worktrees/ that is seeded with the gitignored files and dependencies named in .claude/castor.yaml, or to re-seed one that already exists.
disable-model-invocation: true
---

# /castor:worktree

A `git worktree` checks out tracked files only. Env files and installed dependencies are gitignored, so a fresh worktree is inert until it is seeded from the main checkout. Two scripts do that from the manifest's `worktree` block. They are called by absolute path, and other castor skills and agents call them the same way.

## Create

```bash
${CLAUDE_PLUGIN_ROOT}/skills/worktree/scripts/create <branch> [base-ref] [--no-setup]
```

- Makes `<main checkout>/.worktrees/<branch with / replaced by ->`. The last stdout line is the absolute path; report it and the branch to the user.
- Never run `git worktree add` by hand. Why: git reads the slash in `feat/foo` as a directory, nests the worktree under `.worktrees/feat/`, and leaves that empty parent behind at removal.
- It works from inside another worktree and still lands flat under the main checkout. Why: a worktree made from inside another would nest under it.
- The base defaults to `origin/<base_branch>` from the manifest, else the branch `origin/HEAD` points at. An existing branch is checked out as is, and the base is ignored.
- It refuses when `.worktrees/` is not gitignored: add `.worktrees/` to `.gitignore` first. Why: otherwise every worktree shows as untracked in the main checkout.
- It exits 2 on an empty branch, a leading `-`, any `..`, or a name `git check-ref-format --branch` rejects. Why: the name becomes a path and a git argument.
- It runs `setup` unless `--no-setup` is given. If setup fails, the worktree already exists and a rerun of `create` says so; recover with `setup <path>`. Why: otherwise the user is stuck with a half-set-up worktree.

## Setup

```bash
${CLAUDE_PLUGIN_ROOT}/skills/worktree/scripts/setup [path]
```

Safe to re-run; with no path it seeds the current worktree.

- Symlinks each `seed_files` entry from the main checkout. A missing source warns and continues. Why: whether a seed file is required is the user's call, not the script's.
- Symlinks the first existing `seed_any_of` entry.
- Never overwrites a file already in the worktree, dangling symlinks included. Why: `ln` would write through a dangling link to whatever it points at, outside the worktree.
- Runs each `install` command in order, then `setup` if set. A failure exits 1 naming the command. Why: a silent install failure leaves a worktree that looks ready and fails later, somewhere confusing.
- Refuses the main checkout and any path git does not list as a worktree of this repo. Why: the linked files can carry secrets, and a mistyped path would link them into a directory `.gitignore` does not cover.

## Manifest block

Read from the main checkout's `.claude/castor.yaml` through `shared/castor-config`. Every key is optional; with none, `setup` only prints that the worktree is ready.

```yaml
base_branch: main
worktree:
  seed_files: [.env, .claude/settings.local.json]
  seed_any_of: [client/.env, client/.env.local]
  install: [npm ci]
  setup: scripts/worktree-extra.sh
```

Items cannot contain commas.

## The manifest is code

`worktree.install` and `worktree.setup` run as shell in your checkout. Whoever controls `.claude/castor.yaml` controls what runs, so review changes to it like code. Why: whoever controls the file controls what runs.

## Other worktree skills

- Use `using-git-worktrees` for an ad-hoc worktree that needs no seeding. It is not user-only, so it stays loadable by the model. Why: this skill is user-only so it does not compete with it.
- Use `git-worktree-cleanup` to remove or prune worktrees. This skill never removes one.
