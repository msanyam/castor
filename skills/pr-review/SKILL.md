---
name: pr-review
description: Use when the user runs /castor:pr-review <PR_NUMBER> to review a GitHub pull request and post the result to it as one formal review with inline comments.
disable-model-invocation: true
argument-hint: "<PR_NUMBER>"
---

# /castor:pr-review

Review one pull request and post the findings to it as one formal review.

The human runs this skill, and running it is the consent to post. Why: it posts publicly under the user's account (spec D8).

## Run

1. Validate the argument. It must match `^[1-9][0-9]*$`. Otherwise print `usage: /castor:pr-review <PR_NUMBER>` and stop.
2. Record the head commit: `OID=$(gh pr view <n> --json headRefOid --jq .headRefOid)`. Keep it as the first oid. Why: a review pinned to a commit anchors its inline comments to the code the reviewers saw.
3. Dispatch one agent in the foreground, with this exact first prompt line and no other content:

   ```
   Agent castor:code-reviewer "pr=<n>"
   ```

   Do not summarise the PR, pass findings, fetch the PR or create a worktree. The reviewer owns the fetch and removes its worktree on every exit (spec §4.6).
4. Read its return: `## Agents`, `## Findings` (one fenced JSON array), `## Body`, `## Pre-existing`.
5. If the return is `## Status: BLOCKED`, or `## Findings` holds no JSON array, print the return as it is and stop. Post nothing. Do not retry or review the diff yourself.

## Filter

Write the Findings array to a `mktemp` file, then filter it with `jq` into a second `mktemp` file. Keep a finding only if:

- its `rule` matches the contract's rule-id regex;
- its `line` is an integer of at least 1;
- `file`, `section`, `found`, `why` and `fix` are non-empty strings, as in `docs/contract.md` §Finding.

A present `end_line` that is not an integer of at least `line` is removed, and the finding stays. Why: a rule outside the regex is dropped before posting (contract), a bad `line` is rejected by the API as a 422, and one bad `end_line` must not cost the whole review its inline placement.

```bash
jq -c --arg re '^(lld\.[a-z0-9-]+|guideline:[^#[:space:]]+#[a-z0-9-]+|new:[a-z0-9-]+|[a-z][a-z0-9-]*(:[A-Za-z0-9]+)?)$' '[.[] | select((.rule | type == "string" and test($re)) and (.line | type == "number" and . == floor and . >= 1) and ([.file,.section,.found,.why,.fix] | all(type == "string" and length > 0))) | .line as $l | if has("end_line") and ((.end_line | type == "number" and . == floor and . >= $l) | not) then del(.end_line) else . end]' <findings file> > <kept file>
jq 'length' <findings file>   # compare with the kept file's length; report the difference
```

Report how many findings the filter dropped. Why: the improver aggregates by rule id, so a dropped finding cannot be counted (contract).

Never post `## Pre-existing`. Print it in the conversation after the post step, whether or not the post worked. Why: problems the diff did not cause are shown but are never posted (spec §4.6).

## Build the payload

1. Run `PAYLOAD=$(mktemp /tmp/pr-review-<n>.XXXXXX) && echo "$PAYLOAD"`. Why: a fixed name in shared `/tmp` is guessable and race-able by another process.
2. Save the reviewer's `## Body` to a `mktemp` file, then build the payload with `jq -n` into `$PAYLOAD`. Pass the body with `--rawfile` and the kept findings with `--slurpfile`, so jq does all the escaping. Do not write the JSON by hand.

   ```json
   {
     "commit_id": "<first oid>",
     "body": "<## Body>",
     "event": "COMMENT",
     "comments": [
       {
         "path": "<file>",
         "line": <end_line, or line when there is no end_line>,
         "start_line": <line, only when end_line > line>,
         "side": "RIGHT",
         "start_side": "RIGHT",
         "body": "<finding block, a blank line, then the tail>"
       }
     ]
   }
   ```

   - One `comments` entry per kept finding, with `side` and `start_side` set to `RIGHT`. Why: findings sit on lines the PR added or changed, which are the new version of the file.
   - `line` and `start_line` are JSON numbers, never quoted.
   - Add `start_line` and `start_side` only when `end_line` exists and is greater than `line`. Omit them otherwise, including when `end_line` equals `line`. Why: the API rejects a `start_line` equal to the comment `line`, and one rejected comment fails the whole review.
   - The finding block is `**[<severity>] <section>**`, then bullets `Rule:`, `Found:`, `Why:` and `Fix:` from the finding.
3. Every inline comment ends, after one blank line, with the frozen tail. Findings on the same file and line range become one comment, and its marker lists every `<agent>:<rule>` pair of those findings, comma-separated with no spaces.

   ```
   <sub>Wrong here? 👎 or reply with one line on why; reasons tune the rubric.</sub>
   <!-- agents:<agent>:<rule>[,<agent>:<rule>…] -->
   ```

   - The tail is the last two lines of the comment, as in `docs/contract.md` §Tail. Why: a 👎 or reply then counts against each rule that raised the comment, so precision is measured per rule.
   - Keep the blank line before the tail. Why: markdown folds a line that directly follows a list item into that item.
   - Only inline comments carry the visible tail, not the review body. Why: a 👎 on the review body cannot be traced to one finding.
4. Before posting, write the body as raw markdown to `FAILED=$(mktemp <repo root>/.worktrees/pr-review-<n>-failed.XXXXXX)`. Why: a failed post must not lose the review, and the copy costs nothing on success (source posting skill). The unique name keeps concurrent runs from overwriting each other.

## Post

1. Read the head again. If it differs from the first oid, do not post. Keep the saved body, tell the user the PR moved and to rerun, and stop. Why: the inline anchors would land on code the reviewers never saw.
2. Post with the first oid:

   ```bash
   gh api --method POST "repos/:owner/:repo/pulls/<n>/reviews" --input "$PAYLOAD"
   ```

   Do not use `set -e` around it. Why: it would abort before the exit status is read (source posting skill).
3. On success, print the review URL and the counts.
4. On failure, print the error, the saved body path and the retry command, and keep the payload file. Do not post by another route.
5. On a `422` naming a path and line from the payload, GitHub rejected the whole review for one bad anchor. Move those findings into the body, remove them from `comments`, rebuild the payload and retry, at most twice. If it still fails, post once with `"comments": []` and every finding in the body, and say inline placement failed. Why: a cited line off the diff hunk rejects the entire review (source posting skill).
6. On a `401`, `403` or network error, do not retry. Report as in step 4.
7. A finding moved into the body keeps a hidden `<!-- agents:<agent>:<rule> -->` line right after its block. Why: otherwise its feedback is lost and the rule's posted count shrinks.

## Never

- Never post when the return was BLOCKED or had no Findings array.
- Never edit repo files, stage or commit.
- Never add or reword findings.
