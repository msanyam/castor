---
name: commit
description: Use when the user asks to commit changes ("/commit", "commit this"), or when a ship step needs the work committed. Makes the commit only. Does NOT push and does NOT open or update a PR, use castor:share-pr for that, or castor:commit-and-share-pr for both.
---

# commit

Makes one well-formed commit. It never pushes and never opens a PR.

Castor only orchestrates: the repo's git hooks decide which checks run and when. Run no test, lint or type-check command of your own before committing, and don't invoke `castor:verification-before-completion` for the commit. Why: a check run from here runs the repo's checks twice, or at a time the repo did not choose.

**Arguments:** an optional `path=<worktree>`. When given, run every git command below as `git -C <path> …`.

## Run it in the background

In the main thread, read `${CLAUDE_PLUGIN_ROOT}/shared/background-chore.md` and follow it instead of the steps below. Run the steps here when this thread is `castor:chore-runner`, `path=` is given, there is no `Agent` tool, or the user asks for it here. Why: the main thread should spend only a few lines on a chore.

## Steps

1. **Recon in one call**, before staging. When a `path` was given, begin the call with `worktree='<path>'`, substituting the value. The block sets `w` to it, or to `.` when none, and runs git with `-C "$w"`. Why: the shell variable must not be `path`, which zsh ties to `PATH`. Git lists untracked paths relative to the worktree, so the loop reads them as `$w/$f`:

   ```bash
   w=${worktree:-.}
   git -C "$w" rev-parse --abbrev-ref HEAD
   git -C "$w" status --porcelain
   git -C "$w" diff HEAD --stat
   git -C "$w" diff HEAD
   n=$(git -C "$w" ls-files --others --exclude-standard | wc -l)
   [ "$n" -gt 50 ] && echo "NOTE: $n untracked files, only the first 50 are shown; list the rest with git ls-files --others --exclude-standard"
   i=0; git -C "$w" ls-files -z --others --exclude-standard | while IFS= read -r -d '' f; do
     i=$((i+1)); [ "$i" -le 50 ] || break
     printf '\n=== %s (%s bytes) ===\n' "$f" "$(wc -c <"$w/$f")"
     if file --mime "$w/$f" | grep -q charset=binary; then echo '(binary, skipped)'; else head -c 20000 "$w/$f"; fi
   done
   ```

   - `git diff HEAD` cannot see untracked files, so the last line prints them. A byte count above 20000 means that file was cut: read the rest before writing the message. Why: untracked files are invisible to the diff, so the message would miss them.
   - List untracked files with `-z` and count to 50 inside the loop, not with `head`. Why: git quotes special paths without `-z`, and macOS `head` has no `-z`.
   - If `--stat` shows a very large diff, read the stat only and hand content-dependent work to a subagent.
   - Read the branch diff once per session. Re-read only `git diff --cached` after staging a subset, because that is a different, smaller diff.
2. **Branch guard.** Get the base branch from `${CLAUDE_PLUGIN_ROOT}/shared/base-branch`. On a non-zero exit, stop, show its stderr, and tell the human to set `base_branch` in `.claude/castor.yaml` or run `git remote set-head origin -a`. Why: a guessed base commits to the wrong branch. Why: the script's own "pass a base explicitly" advice is unusable in a skill that takes no argument. On the base branch, stop and offer `git switch -c <name>`. Continue only on a feature branch, or if the user insists.
3. **Review the diff.** Confirm it holds no debug code, secrets, commented-out blocks or unrelated files. Unstage and flag anything that should not go in.
4. **Stage** only the files the user named, or everything (`git add -A`) when the user asked for everything. Never run `git status` after `git add`: `git add` fails loudly on its own.
5. **Message.** Read `${CLAUDE_PLUGIN_ROOT}/skills/commit/references/commit-message.md` and follow it. Run its written-rules search as its own command before choosing the format. Why: a trial read that file and went straight to the message, so a rule in `CONTRIBUTING.md` would have been missed. When it gives the gitmoji format, Read all of `${CLAUDE_PLUGIN_ROOT}/shared/gitmoji.md` before picking the emoji. Add no attribution trailer.
6. **Commit from a file.** Make a directory with `mktemp -d` and write the message to `<dir>/message` with the Write tool. Why: Write refuses to overwrite a file it has not read, so a file that `mktemp` creates first makes the write fail. If the Write fails, stop and report it; do not run `git commit`. Why: that commit would not carry the message, and a ship step or `castor:commit-and-share-pr` would push it. Then run `git -C <path> commit -F <dir>/message` (plain `git commit -F <dir>/message` when no path). Once the commit succeeds or you give up, `rm` the file and `rmdir` the directory. Never pass the message with `-m`. Why: backticks or `$` in a `-m` string corrupt the message or run code.

7. **Ledger.** After a successful commit, first run `git -C <path> rev-parse HEAD` (plain `git rev-parse HEAD` when no path) as its own command and check that it succeeded. Substitute the `path` value for `<path>`. Why: `path` is a skill argument, not a shell variable, so a command that names `${path}` reads the oid of whatever repo the session is in. If it fails, stop and report its stderr to the human, and write no ledger line. Why: a failed rev-parse inside `$(...)` wrote a commit line with an empty oid that /improve-agents can never match. Then append one `commit` line, quoted per `docs/contract.md` §Ledger, passing the literal 40-hex sha it printed to `--arg oid`: `"${CLAUDE_PLUGIN_ROOT}/shared/ledger-append" -C <path> commit --arg oid '<the 40-hex sha>'`. Substitute the `path` value for `<path>` in this same command, and leave out `-C <path>` when no path was given. Why: `path` is a skill argument, not a shell variable, so a command that names `${path}` stamps the line with the session's branch instead of the worktree's, or skips it on a detached HEAD. The script skips when no ledger is set or HEAD is detached. Why: one script owns the ledger path, branch skip and quoting (`docs/contract.md` §Ledger). On a non-zero exit, stop, report the script's stderr to the human, do not retry, and do not continue as if the line was written. Why: a lost line reads as zero fixes and a perfect first-try pass rate to agents-improver. Exit 0 with a `skipped` message means nothing was recorded: do not report "ledger appended" for it, and report what the script printed verbatim. Why: a skip and a write both exit 0.

## When the commit is rejected

- A rejected commit created no commit. Re-stage and run the same `git commit -F` again. Never `git commit --amend` to retry. Why: with no new commit, `--amend` rewrites the previous one, often already pushed, and the branch can no longer fast-forward. If it already happened, `git reset --soft <remote-ref>` restores it; never force-push.
- Read every hook failure in the output before fixing any. Why: each retry restarts the hook suite from the first hook, so fix-retry loops dominate the wall-clock cost.
- If hooks rewrote files, re-add exactly the files staged for this commit and commit again. If they failed unfixably, fix, re-add exactly those files, commit again. Save the list with `git diff --cached --name-only` before committing, and never use `git add -u`. Why: it stages every tracked change, so unrelated edits get committed.
- Never use `--no-verify`. Why: hooks are the only automated gate.
- A hook that cannot find its executable means the workspace lacks dependencies: install them once, then retry.

## Rules

- Never rewrite history, and never force-push. Add a new commit.
- Commit only when the user or a ship step asks.
- Do not list or ask about files the user chose not to stage.
