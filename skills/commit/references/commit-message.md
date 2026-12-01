# Commit message format

Read by `castor:commit` for commit messages and by `castor:share-pr` for PR titles. A PR title uses the same format, written from the whole branch instead of one commit.

## Precedence

Take the first source that gives a format:

1. The repo's `CLAUDE.md`, or `.claude/castor/commit.md`, when it states a commit format.
2. Inference from the repo's own history: `git log -20 --format=%s`. Use the style most of the 20 subjects share; ignore merge and revert subjects.
3. Conventional Commits.

Why: the known sources disagree (one uses `[module] :gitmoji:`, another Conventional Commits), so no single format fits every repo (spec D15).

## Style A: `[module] :gitmoji: description`

```
[module] :<gitmoji>: <short description>
```

- `module` is the area changed, lowercase, with an optional sub-module such as `client/auth`.
- One gitmoji code, the single most fitting one. Common codes: `:sparkles:` new feature, `:bug:` fix, `:recycle:` refactor, `:wrench:` config or tooling, `:white_check_mark:` tests, `:memo:` docs, `:fire:` removal, `:lock:` security, `:rocket:` performance, `:package:` dependencies.
- Imperative mood, lowercase, no period, under 72 characters in all.

```
[client] :sparkles: add credit balance indicator to header
[server/orders] :bug: fix null pointer when an order has no items
[scripts] :wrench: move .nvmrc to repo root
```

## Style B: Conventional Commits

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

## Both styles

- No attribution: no `Co-Authored-By` or any other trailer.
- One concern per commit. When the diff spans several, split it into focused commits.
