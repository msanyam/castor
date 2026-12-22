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
${CLAUDE_PLUGIN_ROOT}/skills/worktree/scripts/create <name> <ref> --detach [--no-setup]
```

- Makes `<main checkout>/.worktrees/<branch with / replaced by ->`. The last stdout line is the absolute path; report it and the branch to the user.
- Never run `git worktree add` by hand. Why: git reads the slash in `feat/foo` as a directory, nests the worktree under `.worktrees/feat/`, and leaves that empty parent behind at removal.
- It works from inside another worktree and still lands flat under the main checkout. Why: a worktree made from inside another would nest under it.
- The base defaults to `origin/<branch>` where `shared/base-branch` names the branch: `base_branch` from the manifest, else the branch `origin/HEAD` points at. With neither, it exits 1; pass a base-ref. Why: a literal default of `main` was the defect `shared/base-branch` replaced (PR 2 review finding 4). An existing branch is checked out as is, and the base is ignored.
- `--detach` checks `<ref>` out under `.worktrees/<name>` with no branch, and needs a non-empty ref (exit 2 without it). Use it for a throwaway worktree such as a PR review. Why: a named branch outlives `git worktree remove` and serves stale code to the next review.
- For a PR review, pass `--no-setup` with `--detach`. Why: `setup` runs the install command from the manifest, and a PR worktree holds PR-controlled content, so running it would run the PR author's code (`code-reviewer` forbids running setup in a PR worktree).
- `--detach` does not fetch, so the ref must already be local (an oid, or a ref the caller fetched). Why: `--detach` is for a ref the caller already has, and the default-base path is the only place `create` fetches.
- A base-ref or ref starting with `-` exits 2. Why: git would read it as an option, and `create feat/q --orphan` would otherwise make an orphan branch.
- It refuses when `.worktrees/` is not gitignored: add `.worktrees/` to `.gitignore` first. Why: otherwise every worktree shows as untracked in the main checkout.
- It exits 2 on an empty branch, a leading `-`, any `..`, or a name `git check-ref-format --branch` rejects. Why: the name becomes a path and a git argument.
- It runs `setup` unless `--no-setup` is given. If setup fails, `create` exits 1, still prints the path as the last stdout line, and names `setup <path>` as the rerun on stderr. Rerun `setup <path>` after fixing, not `create`. Why: otherwise the path is lost and the user is stuck with a half-set-up worktree.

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

An item that contains a comma must be double-quoted: `install: ["a, b", c]` is two items.

## The manifest is code

`worktree.install` and `worktree.setup` run as shell in your checkout. Whoever controls `.claude/castor.yaml` controls what runs, so review changes to it like code. Why: whoever controls the file controls what runs.

## Other worktree skills

- Use `using-git-worktrees` for an ad-hoc worktree that needs no seeding. It is not user-only, so it stays loadable by the model. Why: this skill is user-only so it does not compete with it.
- Use `git-worktree-cleanup` to remove or prune worktrees. This skill never removes one.
