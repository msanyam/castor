---
name: commit-and-share-pr
description: Use when the user asks in one go to commit and open or update a pull request ("/commit-and-share-pr", "commit and open a PR"). Runs castor:commit, then castor:share-pr. Does NOT merge, and does NOT stand in for the repo's `ship` list when castor:implement-feature ships.
---

# commit-and-share-pr

Runs `castor:commit`, then `castor:share-pr`. The main thread invokes each with the Skill tool and follows it as written. Do not do their steps from memory. Why: a later change to either skill then carries over here.

Each skill hands its work to the background. Wait for the chore's report before the next step. Why: the next step needs the commit, which may not exist until the report.

Running this skill is the user asking for both the commit and the PR, so do not ask again between them. Never merge the PR or turn on auto-merge. Why: the user asked for a PR, and the merge stays theirs.

## Steps

1. **Look for something to commit.** Run `git status --porcelain` and `git rev-parse HEAD`, and keep the sha as `before`. On a non-zero exit from either, stop and show its stderr. Why: a failed status reads as a clean tree, and the branch would ship without the work.
   - Status printed nothing: say there is nothing to commit and go to step 3. `castor:share-pr` decides what the branch needs: a new PR, an update, or a stop when nothing is ahead of the base.
2. **Commit.** Invoke `castor:commit`, once per part when the work is split into several commits. When the user's request leaves changes out, say at dispatch that no PR will be opened while those changes remain. Why: the user should not wait for a PR that is not coming. Go on only when both hold:
   - it finished with no failed check and no stop of any kind (from a chore, a `DONE` report), and
   - `git rev-parse HEAD` now differs from `before`.

   A hook rejection that `castor:commit` fixed and then committed counts as success. Otherwise report its reason and stop: no push, no PR. Why: a push after a failed commit publishes a branch that is missing the work, or that a hook rejected. If a commit was made before the stop, say it is local only.
3. **Share.** Invoke `castor:share-pr`. When changes the user left out of the request are still there after the last commit, skip it: report the commit (step 4) and stop. Do not commit or stash the rest to get past it. Why: `castor:share-pr` stops on a dirty tree, and the user chose what goes in.
4. **Report** what was committed, or that nothing was, and the PR URL. When `castor:share-pr` stopped, say where, and that the commit is local or pushed without a PR.
