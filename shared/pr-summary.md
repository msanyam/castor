# pr-summary

The block that opens a PR body, under `## Summary`. People copy it from there into a chat message, so it must make sense without the diff. Why: a reader in chat sees these lines and nothing else.

## Shape

```markdown
- <PR URL>

- Why:
  - <what was wrong or missing before this PR>
- What:
  - <what this PR changes>
```

- The block is the only text of yours under `## Summary`: no intro sentence, bold or sub-heading. Why: anything more gets copied into the message.
- **Links.** This PR's URL first. For related PRs, such as a stack, add one `- <URL>` line each under it, when the human names them or the block already lists them. Why: one message then covers the whole stack.
- **Why and What** each take 1-3 sub-bullets, each one line holding one sentence of about 120 characters at most. Why: a longer line wraps in chat and goes unread.
- Plain words about behavior and design, with no file list. Why: the diff and the LLD already list files.

## Where the words come from

- **A stack.** Why and What describe the whole stack and read the same on every PR in it. When the human names a PR of the stack that has a block, copy its Why and What as they are; do not write your own. Why: two wordings read as two pieces of work.
- **No block in the body yet:** Why from hld-writer's Problem, What from the commits. Condense them; do not paste them in. With no hld-writer text, use the commits and diff.
- **Any update, full refresh included:** start from the block already in the body. Change a line only when the new commits made it wrong or added something a reader needs, and keep the links and any hand edits. Why: it may be the stack's wording, or reworded by the human before sharing it.
- **An older body** with prose under `## Summary`: build the block from that prose, its `## Problem` and the new commits, then replace the prose and drop `## Problem`. Why: an incremental update runs no hld-writer, so they are the only record of the earlier work, and keeping them would say it twice.
- Leave anything between HTML comment markers where it is. Why: another step owns it.

## Goals and user stories

`## Goals` and `## User stories` are about this PR only, even in a stack. Why: the block already tells the stack's story, and a reviewer needs to know what this PR alone delivers.

- **User stories:** 1-3 bullets, "As a <who>, I can <do what>, so that <benefit>", from what this PR's diff changes for them. Leave the section out when it changes nothing anyone can do. Why: an invented story reads as a promise.
- On an incremental update, add `## User stories` if the body lacks it, and change Goals and stories only for what the new commits changed. Why: hand edits stay.

## This PR's own link

On a create the URL does not exist until `gh pr create` returns. Write the body without the first line, create, then add `- <URL>` and a blank line above `- Why:` in the body file and run `gh pr edit <URL> --body-file <body-file>`. Why: the block is copied with its link. If that edit fails, say the PR was created and its link line is missing.
