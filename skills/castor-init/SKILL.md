---
name: castor-init
description: Use when a repo has no .claude/castor.yaml yet, or the human wants to create or regenerate it
disable-model-invocation: true
---

# Castor Init

Propose a `.claude/castor.yaml` for this repo, ask once, write it, and confirm it parses.

The human runs this skill. Why: it writes config that other castor skills act on, so invoking it is the consent to write (spec D7).

## The manifest

Restricted YAML: scalars, flow lists `[a, b]`, one level of nesting, and the block lists `reviewers:` and `writers:`. Why: bash 3.2 has no YAML parser and castor adds no runtime dependency (spec D5).

```yaml
version: 1
base_branch: main
ledger: docs/castor/ledger.jsonl
verify: [npm test, "npm run lint"]
ship: [castor:commit, castor:share-pr]
worktree:
  seed_files: [.env, .claude/settings.local.json]
  seed_any_of: [client/.env, client/.env.local]
  install: [touch .installed]
  setup: scripts/worktree-extra.sh
reviewers:
  - agent: castor:lld-reviewer
  - agent: migration-reviewer
    when: SQL under db/migrations/
writers:
  - agent: castor:code-writer
```

An item that contains a comma must be double-quoted.

## Steps

1. **Work out the main checkout.** Run `dirname "$(git rev-parse --path-format=absolute --git-common-dir)"`. The manifest lives at `<main>/.claude/castor.yaml`, even when you run from a linked worktree. Why: `castor-config` reads only the main checkout's file, so a manifest written elsewhere is never read (spec D5).

2. **Read what exists.** If the manifest exists, read it and propose changes to it, not a replacement. Read `CLAUDE.md` if present.

3. **Propose each key from its source.**
   - `version`: `1`.
   - `base_branch`: the branch `origin/HEAD` points at (`git symbolic-ref --short refs/remotes/origin/HEAD`, minus the `origin/` prefix). If `origin/HEAD` is unset, leave the key out and say so.
   - `verify`: the test, lint and type-check commands in the `CLAUDE.md` command block. If there is none, leave it out.
   - `ship`: the default shown above.
   - `writers:` and `reviewers:`: list the agents available in this session besides castor's own, and offer each as a writer or a reviewer. Add a `when:` line only when the human gives a condition.
   - `worktree`: ask which gitignored files a new worktree needs (`seed_files`, `seed_any_of`), the install commands, and any extra setup script. Write only what the human names. Never guess a file list.
   - `ledger`: write `ledger: docs/castor/ledger.jsonl` only if the human opts in.

4. **Ask once.** Show the whole proposed file in one message and ask for approval or edits in the same message. Apply the human's edits without a second round unless they change a key's meaning.

5. **Write it.** Create `<main>/.claude/` if needed, then write the file. Keep the keys in the order shown. Do not write a key the human did not accept.

6. **Warn about code.** Say that `worktree.install` and `worktree.setup` run as shell in the human's checkout, so the file is code to review in PRs. Why: whoever controls the file controls what runs (spec 4.1).

7. **Confirm it parses.** Run `${CLAUDE_PLUGIN_ROOT}/shared/castor-config get version` and check it prints `1`. If it prints nothing or exits non-zero, show the output, fix the file and run it again. Why: spec 4.1 requires the output to parse with `castor-config`.

## Out of scope

Do not warn about agent or skill descriptions, offer to move rules between files, or report drift against an earlier manifest. Why: spec 4.1 limits this skill to proposing, asking once and writing.
