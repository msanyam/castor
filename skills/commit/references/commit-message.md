# Commit message format

Read by `castor:commit` for commit messages and by `castor:share-pr` for PR titles. A PR title uses the same format, written from the whole branch instead of one commit.

## Precedence

Take the first source that gives a format:

1. The repo's `CLAUDE.md`, or `.claude/castor/commit.md`, when it states a commit format.
2. Inference from the repo's own history: `git log -20 --format=%s`. Use the style most of the 20 subjects share; ignore merge and revert subjects.
3. Gitmoji, in the format below.

Why: a repo's own convention wins because its history and tooling already depend on it. Gitmoji is castor's default when a repo has none.

## Gitmoji: `[module] :<shortcode>: description`

```
[module] :<shortcode>: <short description>
```

This is the [gitmoji specification](https://gitmoji.dev/specification)'s `<intention> [scope] <message>` with the scope first, in brackets, which is how castor's repos write it.

- `module` is the area changed, lowercase, with an optional sub-module such as `client/auth`.
- One emoji from `shared/gitmoji.md` at the plugin root (`../../../shared/gitmoji.md` from this file). Read the whole file before choosing; do not search it for the code you already have in mind. Why: a search hides a better fit, and a meaning recalled from memory is often wrong: `:rocket:` is deploying, not performance.
- Write it in the `:<shortcode>:` form, not as the emoji character. Why: a shortcode can be typed and searched in any terminal, and GitHub renders it.
- Imperative mood, lowercase, no period, under 72 characters in all.

```
[client] :sparkles: add credit balance indicator to header
[server/orders] :bug: fix null pointer when an order has no items
[scripts] :wrench: move .nvmrc to repo root
```

## Choosing the emoji

When more than one fits, go down this list and stop at the first that decides:

1. A change that breaks callers takes `:boom:`. Why: a reader must not miss a break.
2. Pick by why the change was made, not by which files it touched. A bug fix that adds a test is `:bug:`, not `:white_check_mark:`. Why: the emoji states the intent, and the files are already in the diff.
3. Take the most specific meaning over the general one: `:ambulance:` over `:bug:` for a critical hotfix, `:coffin:` over `:fire:` for dead code, `:pencil2:` over `:bug:` for a typo. Why: the general one drops information the list can carry.

A PR title takes the emoji of the PR's main purpose, the reason the branch exists, and the module that purpose changed. It is not the latest commit's emoji or the most frequent one, and supporting commits (tests, docs, review fixes, a version bump) do not change it. Why: the title is what the merge history keeps.

## Conventional Commits

Use this only when precedence step 1 or 2 gives it.

```
type: description
```

- `type` is one of `feat`, `fix`, `chore`, `docs`, `style`, `refactor`, `test`, `perf`, `ci`.
- Imperative mood, present tense, no period, at most 15 words. Name what changed, not how.

```
feat: add user authentication
fix: resolve memory leak in data processor
chore: update dependencies
```

## All formats

- No attribution: no `Co-Authored-By` or any other trailer.
- One concern per commit. When the diff spans several, split it into focused commits.
