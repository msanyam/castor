# castor

Claude Code plugin for building features in existing codebases: a brainstorm, plan, TDD, debug, and review workflow, plus git maintenance skills for the team.

## Skills

**Git maintenance** (user-invoked only; start with `--dry-run` to see the report without changing anything):

| Command | What it does |
|---|---|
| `/castor:git-worktree-cleanup [--dry-run] [--all]` | Finds merged, orphaned, and stale git worktrees (including Conductor workspaces), reports disk usage, and removes only what is provably safe after one confirmation. |
| `/castor:git-branch-cleanup [--dry-run] [--local] [--remote]` | Finds local and remote branches whose exact tip is merged (including squash merges), and deletes them after separate local and remote confirmations. |

**Workflow skills** (absorbed from superpowers): invoked as `castor:<name>` and auto-triggered by the SessionStart bootstrap.

| Skill | When it applies |
|---|---|
| `castor:implement-feature` | Before any code change (a feature, a fix, or a refactor): sizes the task and routes it. |
| `castor:spec-review` | A spec, plan, or design doc needs an independent review, on its own or against its implementation. |
| `castor:brainstorming` | Before any creative work: turn an idea into a design. |
| `castor:writing-plans` | A spec exists and a multi-step task needs a plan. |
| `castor:subagent-driven-development` | Execute a plan with independent tasks via subagents. |
| `castor:test-driven-development` | Any feature or bugfix, before writing implementation code. |
| `castor:systematic-debugging` | Any bug, test failure, or unexpected behavior. |
| `castor:verification-before-completion` | Before claiming work is done, fixed, or passing. |
| `castor:requesting-code-review` | After completing tasks or major features. |
| `castor:receiving-code-review` | Before acting on review feedback. |
| `castor:using-git-worktrees` | Feature work that needs isolation from the current workspace. |
| `castor:finishing-a-development-branch` | Implementation is done; decide how to integrate. |
| `castor:writing-skills` | Creating or editing skills. |
| `castor:using-castor` | The bootstrap that teaches the session to find and use skills. |
| `castor:castor-init` | A repo has no `.claude/castor.yaml` yet, or you want to create or regenerate it. |
| `castor:commit` | Commit changes only; it does not push or open a PR. |
| `castor:share-pr` | The work is done and you want a pull request opened or refreshed for the current branch; it does not commit. For work split across several PRs, it also keeps a task checklist in the PR body; after merges, ask "refresh the task checklist" to update the ticks. |
| `castor:commit-and-share-pr` | `/castor:commit-and-share-pr`: commit, then open or refresh the pull request. It runs the two skills above, stops if the commit fails, and never merges. |
| `castor:worktree` | `/castor:worktree`: create a project worktree under `.worktrees/` seeded with the gitignored files and dependencies named in `.claude/castor.yaml`, or re-seed one. |
| `castor:code-review` | `/castor:code-review`: a local review of the current checkout's changes against the base branch, printed in the terminal. |
| `castor:pr-review` | `/castor:pr-review <PR_NUMBER>`: review a GitHub pull request and post one formal review with inline comments. |
| `castor:resolve-pr-comments` | A pull request has AI review comments that need triage. |
| `castor:improve-agents` | `/castor:improve-agents`: turn human feedback on agent-written work into small, evidence-backed edits to the repo's agents, skills and guidelines, then open a draft PR after you approve the push. |

**Agents** (dispatched by the skills above, not invoked directly):

| Agent | What it does |
|---|---|
| `spec-reviewer` | Reviews a spec or plan, alone or against its implementation, and cuts the work to the least code that satisfies it. |
| `lld-reviewer` | Reviews a plan's low-level design (file tree, call stacks, contracts, slices) before code is written. |
| `code-reviewer` | Fully reviews a change before merge: picks reviewers for the diff, runs them in parallel and returns merged findings (`local` or `pr=<n>`). |
| `code-writer` | Writes implementation code from a spec and frozen contracts, in parallel with the tests that check it. |
| `test-writer` | Writes unit tests from a behavior spec, in parallel with the code that satisfies it. |
| `lld-writer` | Writes a low-level design (file tree, call stacks, contracts, slices) before code exists, or maps one from existing code. |
| `hld-writer` | Writes a one-screen high-level design (problem, goals, architecture diagram), before code exists or from existing code. |
| `work-manager` | Builds one slice of an approved plan: sizes it, runs the test-writer and writer pairs in parallel, reviews each task and returns a slice report. |
| `agents-improver` | Turns human feedback on agent-written work into small, evidence-backed rule edits in a worktree; it never commits or pushes. |
| `chore-runner` | Makes a commit, or opens or updates a pull request, in the background from a brief and returns a short status; it never edits source files. |

**Commit subjects and PR titles** follow [gitmoji](https://gitmoji.dev), for example `[client] :sparkles: add credit balance indicator to header`. A repo's written rules win: a commit-lint config, `.claude/castor/commit.md`, `CLAUDE.md`, `AGENTS.md` or `CONTRIBUTING.md` that states a format. Without one it is gitmoji, whatever past commits look like. The rules are in [commit-message.md](skills/commit/references/commit-message.md) and the emoji list in [shared/gitmoji.md](shared/gitmoji.md).

**Checks:** `castor:commit`, `castor:share-pr` and `castor:finishing-a-development-branch` run no tests or lint to gate a commit, push or merge. The repo's git hooks decide what runs and when, so a repo without hooks gets no local check there. The build skills still run tests while they work. A `verify:` key left in `.claude/castor.yaml` is ignored.

**Diagnosis:** `/castor:diagnose-castor` explains why a castor session went wrong (repeated work, ignored plans, a skill that did not fire, cost) and can build a bug report for the maintainers.

If superpowers is installed, disable it: both plugins inject the same bootstrap. See [docs/migration.md](docs/migration.md) for the steps to move over.

## Install

Pick a scope. The plugin is identical in all three; scope only decides who gets it.

| Scope | Who gets it | Where it is recorded |
|---|---|---|
| `user` | You, in every project | `~/.claude/settings.json` |
| `project` | Everyone who clones a repo, prompted to install on trust | `.claude/settings.json` (commit it) |
| `local` | You, in one project only | `.claude/settings.local.json` (gitignored) |

### Globally (all your projects)

```bash
claude plugin marketplace add msanyam/castor
claude plugin install castor@castor --scope user
```

Or inside a session: `/plugin marketplace add msanyam/castor`, then `/plugin install castor@castor`.

### Locally (one project, just you)

Run from inside that project:

```bash
claude plugin marketplace add msanyam/castor
claude plugin install castor@castor --scope local
```

### For a whole team's repo (shared, committed)

```bash
claude plugin marketplace add msanyam/castor
claude plugin install castor@castor --scope project
```

Commit the resulting `.claude/settings.json`, and check it contains both entries below; add `extraKnownMarketplaces` by hand if it is missing. Teammates are then prompted to install the plugin the first time they open the repo in Claude Code and trust it.

```json
{
  "extraKnownMarketplaces": {
    "castor": { "source": { "source": "github", "repo": "msanyam/castor" } }
  },
  "enabledPlugins": { "castor@castor": true }
}
```

Restart Claude Code after installing, then type `/castor:` to see the commands.

### Update and remove

```bash
claude plugin marketplace update castor
claude plugin update castor@castor
claude plugin uninstall castor@castor --scope <user|project|local>
```

## Develop

Load the plugin straight from a checkout, without installing:

```bash
claude --plugin-dir /path/to/castor
claude plugin validate /path/to/castor
```

Layout:

```
.claude-plugin/plugin.json        plugin manifest (name = command prefix)
.claude-plugin/marketplace.json   makes this repo installable as a marketplace
skills/<name>/SKILL.md            one directory per skill
agents/<name>.md                  one file per agent
shared/                           files read by more than one skill or agent (manifest reader, rubrics, gitmoji list)
```

Contributor rules, upstream merge steps, and tests are in `AGENTS.md`.

To release, bump `version` in both `plugin.json` and `marketplace.json` (`claude plugin tag` checks they agree). Users only receive updates when the version changes.

## Safety model

- Nothing is deleted without a confirmation that lists the exact items.
- Worktrees are removed without `--force`; branches are deleted only when their exact tip is proven merged.
- Remote deletes need their own confirmation and cover only your own branches.
- If your permission rules deny a delete (for example `git branch -d`), the skill stops and prints the commands for you to run instead of working around the denial.

Includes content from [superpowers](https://github.com/obra/superpowers) by Jesse Vincent, MIT; see LICENSE. The emoji list is from [gitmoji](https://gitmoji.dev) by Carlos Cuesta, MIT; see [shared/gitmoji.LICENSE](shared/gitmoji.LICENSE).
