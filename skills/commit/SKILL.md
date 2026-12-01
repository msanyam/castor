---
name: commit
description: Use when the user asks to commit changes ("/commit", "commit this"), or when a ship step needs the work committed. Makes the commit only. Does NOT push and does NOT open or update a PR, use castor:share-pr for that.
---

# commit

Makes one well-formed commit after the repo's own checks pass. It never pushes and never opens a PR.

**Arguments:** an optional `path=<worktree>`. When given, run every git command below as `git -C <path> …`, and run `verify` commands from that directory.

## Steps

1. **Verify first.** Run each line of `${CLAUDE_PLUGIN_ROOT}/shared/castor-config list verify`. If that is empty, use the test, lint and type-check commands in the repo's `CLAUDE.md`. If both are empty, say so and continue. Any failure stops here: report it, do not commit. Why: the green gate before ship (spec §4.7).
2. **Recon in one call**, before staging. Set `w` to the `path` value, or `.` when none, and run git with `-C "$w"`. Git lists untracked paths relative to the worktree, so the loop reads them as `$w/$f`:

   ```bash
   w=${path:-.}
   git -C "$w" rev-parse --abbrev-ref HEAD
   git -C "$w" status --porcelain
   git -C "$w" diff HEAD --stat
   git -C "$w" diff HEAD
   n=$(git -C "$w" ls-files --others --exclude-standard | wc -l)
   [ "$n" -gt 50 ] && echo "NOTE: $n untracked files, only the first 50 are shown; list the rest with git ls-files --others --exclude-standard"
   git -C "$w" ls-files --others --exclude-standard | head -50 | while read -r f; do
     printf '\n=== %s (%s bytes) ===\n' "$f" "$(wc -c <"$w/$f")"
     if file --mime "$w/$f" | grep -q charset=binary; then echo '(binary, skipped)'; else head -c 20000 "$w/$f"; fi
   done
   ```

   - `git diff HEAD` cannot see untracked files, so the last line prints them. A byte count above 20000 means that file was cut: read the rest before writing the message. Why: untracked files are invisible to the diff, so the message would miss them.
   - If `--stat` shows a very large diff, read the stat only and hand content-dependent work to a subagent.
   - Read the branch diff once per session. Re-read only `git diff --cached` after staging a subset, because that is a different, smaller diff.
3. **Branch guard.** On the base branch (`castor-config get base_branch`, else the branch `origin/HEAD` points at: `git symbolic-ref --short refs/remotes/origin/HEAD` minus `origin/`), stop and offer `git switch -c <name>`. Continue only on a feature branch, or if the user insists.
4. **Review the diff.** Confirm it holds no debug code, secrets, commented-out blocks or unrelated files. Unstage and flag anything that should not go in.
5. **Stage** only the files the user named, or everything (`git add -A`) when the user asked for everything. Never run `git status` after `git add`: `git add` fails loudly on its own.
6. **Message.** Read `${CLAUDE_PLUGIN_ROOT}/skills/commit/references/commit-message.md` and follow it. Add no attribution trailer.
7. **Commit from a file.** Make a path with `mktemp`, write the message to it with the Write tool, run `git -C <path> commit -F <file>` (plain `git commit -F <file>` when no path), then remove the file. Never pass the message with `-m`. Why: backticks or `$` in a `-m` string corrupt the message or run code.

8. **Ledger.** After a successful commit, append one `commit` line, skipped when `castor-config get ledger` is empty: `w=${path:-.}; l=$("${CLAUDE_PLUGIN_ROOT}/shared/castor-config" get ledger); b=$(git -C "$w" branch --show-current); if [ -n "$l" ] && [ -n "$b" ]; then case $l in /*) ;; *) l="$(dirname "$(git -C "$w" rev-parse --path-format=absolute --git-common-dir)")/$l";; esac; mkdir -p "$(dirname "$l")"; jq -nc --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg b "$b" --arg o "$(git -C "$w" rev-parse HEAD)" '{ts:$ts,branch:$b,event:"commit",oid:$o}' >> "$l"; fi`. Set `w` in this same command (`path` when given, else `.`). Why: shell variables do not survive between Bash calls, so an unset `w` reads the wrong repo. Quoting and the detached-HEAD skip follow `docs/contract.md` §Ledger. Why: repos without a ledger keep none (implementing-features §5).

## When the commit is rejected

- A rejected commit created no commit. Re-stage and run plain `git commit`. Never `git commit --amend` to retry. Why: with no new commit, `--amend` rewrites the previous one, often already pushed, and the branch can no longer fast-forward. If it already happened, `git reset --soft <remote-ref>` restores it; never force-push.
- Read every hook failure in the output before fixing any. Why: each retry restarts the hook suite from the first hook, so fix-retry loops dominate the wall-clock cost.
- If hooks rewrote files, re-add exactly the files staged for this commit and commit again. If they failed unfixably, fix, re-add exactly those files, commit again. Save the list with `git diff --cached --name-only` before committing, and never use `git add -u`. Why: it stages every tracked change, so unrelated edits get committed.
- Never use `--no-verify`. Why: hooks are the only automated gate.
- A hook that cannot find its executable means the workspace lacks dependencies: install them once, then retry.

## Rules

- Never rewrite history, and never force-push. Add a new commit.
- Commit only when the user or a ship step asks.
- Do not list or ask about files the user chose not to stage.
