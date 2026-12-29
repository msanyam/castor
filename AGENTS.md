# castor — Contributor Guide

## What castor is

castor is a team plugin in a public repo (github.com/msanyam/castor, marketplace at the repo root) for building features in existing codebases. It absorbed [superpowers](https://github.com/obra/superpowers) v7.0.0 (MIT, Jesse Vincent) with full git history, and adds git maintenance skills and a session-diagnosis skill. The workflow skills (brainstorming, planning, TDD, debugging, review) are upstream content. `diagnose-castor` is upstream's `diagnosing-superpowers` skill, renamed and retargeted to castor. The git cleanup skills and the plugin packaging are castor's own. Keep internal detail out of the repo. Why: it is public.

## Naming rule

Keep upstream names and conventions where castor carries upstream content; use castor names everywhere else. Why: every renamed or rewritten upstream file becomes a merge conflict on the next merge from superpowers, and the superpowers-evals scenarios check the upstream scratch path (`.superpowers/sdd`).

| Keep upstream | Castor name |
|---|---|
| Upstream skill dirs and `name:`s | Plugin, marketplace, repo URLs |
| `superpowers:<name>` cross-references in upstream skill text (bridged by a one-line alias in hooks/session-start) | New skills and agents |
| Scratch path in user projects (`.superpowers/sdd`) | Output paths in user projects (`docs/castor/specs`, `docs/castor/plans`), castor config/state (`.claude/castor.yaml`, `.claude/castor/<agent>.md`, `~/.castor/`) |
| hooks/session-start structure | diagnose-castor, the using-castor bootstrap |
| Upstream tests for kept code | AGENTS.md, README, issue template |

Named exception to "Upstream skill dirs and `name:`s": the bootstrap skill is `using-castor`, renamed from upstream's `using-superpowers`, because its name is the `castor:<name>` identity a user sees (the `diagnose-castor` precedent). Only its `name:` line changed; the body is still upstream text.

Specs and plans go to `docs/castor/`, not upstream's `docs/superpowers/`. Each skill that saves or opens one also looks in `docs/superpowers/`. Why: repos that used superpowers, or castor before 0.8.0, still have files there. Upstream tests and prompts that plant a plan in `docs/superpowers/` stay as they are. Why: they pass the plan's path explicitly, so they still work, and editing them would add merge conflicts.

Edit an upstream file only when castor must behave differently, and keep the edit minimal. Why: each edit is a future merge conflict.

## Stale scan and the cleanup skills

`shared/stale-scan` takes over the local classification in `git-worktree-cleanup` and `git-branch-cleanup` when either is next edited; move that skill onto it then. Remote-branch handling stays in the skill. Why: rewriting two shipped skills is a separate change, and two copies of the rules already differ.

## Pulling upstream

```bash
git remote add superpowers https://github.com/obra/superpowers.git   # once
git fetch superpowers
git merge superpowers/main
```

Upstream files castor edits in place: hooks/session-start, skills/brainstorming/SKILL.md, skills/brainstorming/scripts/server.cjs, skills/requesting-code-review/SKILL.md, skills/using-castor/SKILL.md (the directory was renamed from skills/using-superpowers with `git mv`, so upstream merges follow the rename), skills/writing-plans/SKILL.md, skills/writing-skills/SKILL.md, skills/subagent-driven-development/SKILL.md, skills/using-git-worktrees/SKILL.md, skills/finishing-a-development-branch/SKILL.md, skills/verification-before-completion/SKILL.md, tests/brainstorm-server/branding.test.js, tests/hooks/test-session-start.sh, tests/claude-code/run-skill-tests.sh, skills/diagnose-castor/**, tests/diagnose-castor/**, `.github/ISSUE_TEMPLATE/diagnosis_report.md`, `.gitignore`, `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, README.md, AGENTS.md.

Conflict rules:

- Modify/delete on a file castor cut: `git rm` it. Why: a cut unit only conflicts when upstream edits it, and re-deleting it costs nothing.
- Content conflict in a castor-edited file: keep castor's version and re-apply the upstream change by hand. Why: taking upstream's side silently reverts castor's intended change.
- `.claude-plugin/*.json`: always keep castor's name (`castor`) and castor's version. Why: upstream bumps the version every release, and taking upstream's renames the plugin to superpowers, breaking every `castor:<name>`.
- README.md and AGENTS.md were replaced outright: drop upstream's changes to them.

After every merge, check what arrived without conflict, then re-run the tests. Why: new upstream files under cut paths and new upstream lines in diagnose-castor merge silently.

```bash
git grep -n -E "obra/superpowers|\.superpowers/diagnosing|diagnosing-superpowers" -- skills/diagnose-castor .github   # must return nothing
git diff --name-status --diff-filter=A ORIG_HEAD HEAD   # new files under cut paths (harness manifests, docs/superpowers/**, tests/<harness>/): git rm them
```

Why: a stray upstream URL in diagnose-castor would file castor users' session reports on upstream's public tracker.

## Tests

Run each line from the repo root.

```bash
claude plugin validate .
npm ci --prefix tests/brainstorm-server
npm test --prefix tests/brainstorm-server
bash tests/hooks/test-session-start.sh
bash tests/hooks/test-run-hook-cmd-windows.sh
bash tests/shell-lint/test-lint-shell.sh
bash tests/claude-code/test-sdd-workspace.sh
bash tests/systematic-debugging/test-find-polluter.sh
bash tests/writing-skills/test-render-graphs.sh
bash tests/diagnose-castor/test-skill-structure.sh
bash tests/evals/test-stage-scenarios.sh
bash tests/evals/test-summarize-baseline.sh
bash tests/evals/test-run-baseline-guard.sh
bash tests/castor/test-skills-and-agents.sh
bash tests/castor/test-castor-config.sh
bash tests/castor/test-worktree-scripts.sh
bash tests/castor/test-contract.sh
bash tests/castor/test-base-branch.sh
bash tests/castor/test-pr-checklist.sh
bash tests/castor/test-ledger-append.sh
bash tests/castor/test-history-dirs.sh
bash tests/castor/test-stale-scan.sh
```

`test-run-baseline-guard.sh` checks the run-root guard in `scripts/evals/run-baseline` and that a dirty `shared/` marks the run dirty. Why: the guard is the only thing stopping eval runs from loading the human's own `CLAUDE.md` again.

The LLM-driven suites (`tests/claude-code/test-subagent-driven-development*.sh`, `tests/claude-code/test-worktree-native-preference.sh`, `tests/explicit-skill-requests`) run only on request. Why: they run real Claude sessions in permissive modes and take 3–30+ minutes each.

## One-time setup

The `automated-issue-report` label must exist on msanyam/castor: `gh label create automated-issue-report --repo msanyam/castor`. Why: diagnose-castor's `gh issue create --label` aborts when the label is missing.

## Evals

Behavioral evals run the upstream harness ([superpowers-evals](https://github.com/prime-radiant-inc/superpowers-evals), CLI `quorum`) against castor. The harness lives in `evals/` (gitignored clone, never edited; `git pull` updates it). Castor's own glue is `scripts/evals/`.

One-time setup:

```bash
brew install oven-sh/bun/bun                       # bun >= 1.3.14
git clone https://github.com/prime-radiant-inc/superpowers-evals evals
(cd evals && bun install)
git clone https://github.com/prime-radiant-inc/gauntlet ~/.castor/gauntlet
(cd ~/.castor/gauntlet && bun install --ignore-scripts && bun link)
export PATH="$HOME/.bun/bin:$PATH"                 # add to your shell profile
claude setup-token                                 # prints a subscription token
# put it in evals/.env as CLAUDE_CODE_OAUTH_TOKEN=<token>, then: chmod 600 evals/.env
```

`bun link` installs `gauntlet` into `~/.bun/bin`, which is not on PATH by default. Why: the runner's preflight fails on a missing `gauntlet` instead of fixing PATH for you, so a setup gap stays visible. Install Gauntlet with `--ignore-scripts`. Why: Gauntlet's `prepare` script runs `scripts/install-hooks.sh`, which writes a `bun run typecheck` pre-commit hook to `git rev-parse --git-path hooks`. With a global `core.hooksPath`, that resolves to the global hooks dir. The hook then overwrites the global pre-commit and blocks commits in every repo without a `typecheck` script. This happened on 2026-11-08. Keep the token in `evals/.env`, not in your shell profile or on a command line. Why: bun loads that file for the harness, it sits inside the gitignored clone so it can't be committed, and `chmod 600` keeps other local users out. The runner's preflight checks that a token is set, without printing it: an exported value wins, else `evals/.env.local`, else `evals/.env` (the first file that defines the key wins), and the token must start with `sk-ant-oat` and be at least 50 characters. Why: bun loads `.env.local` over `.env`, so checking only `.env` checks the wrong file; a prefix-only check passes a short stub (the 2026-11-08 placeholder was 7 characters) that fails inside every paid run; the floor of 50 is a heuristic under half the observed real length (108), so a format change does not block a good token.

Run the baseline from the repo root:

```bash
scripts/evals/run-baseline                                       # sentinel tier, 3 trials, ~40 runs, 2-3 hours
scripts/evals/run-baseline --scenarios triggering-writing-plans --trials 1   # smoke run
```

Fixed (no flag overrides them): agent `claude`, credential `opus5_sub` (Opus 5 on the Claude subscription), grader `claude-sonnet-5`, tier `sentinel`, `--jobs 2`. The harness hands the agent only `CLAUDE_CODE_OAUTH_TOKEN` (`evals/src/credentials/scope.ts`, `claudeOAuth`), and Gauntlet's grader prefers that token over `ANTHROPIC_API_KEY` (`evals/src/runner/gauntlet-env.ts`). So both models run on the subscription, and a stray `ANTHROPIC_API_KEY` in your shell isn't used. The runner stages the scenarios with `superpowers:<skill>` rewritten to `castor:<skill>` in each scenario's checks and story. Why: native `Skill` calls match by exact name, so unrewritten checks fail against castor. In a scenario whose `post()` names `docs/superpowers`, it also rewrites that path to `docs/castor`. Why: such a scenario checks where castor writes; the others plant files in the old folder, which castor must still find. Run dirs (transcripts, verdicts) go to `/Users/Shared/castor-eval-runs/<stamp>/`, created mode 700 if absent; if it exists, the runner requires you own it, refuses a symlink, and forces 700. Why: the repo is public and transcripts can hold sensitive tool output. The root is outside `$HOME`. Why: Claude Code loads `CLAUDE.md`, `.claude/CLAUDE.md`, `.claude/rules/` and `CLAUDE.local.md` from every ancestor of the agent's cwd, and on 2026-11-08 runs under `~` loaded the human's own `~/.claude/CLAUDE.md` into the agent under test. The runner refuses to start if the run root or any ancestor holds one of those, and re-checks before each trial. Only the summary, `docs/evals/baseline-<date>.md` (scenario names and counts), enters the repo. A smoke run writes that file too, and the runner refuses to overwrite an existing one (it checks before the first trial). Why: a same-day smoke run would otherwise replace the committed baseline. Move or delete the smoke file before the real run.

- Both models draw on the subscription's usage limits, not per-token billing; the `$` figures `quorum` prints are list-price estimates. Why: on 2026-11-08 the human capped eval cash spend at $2, which a Bedrock baseline (projected $30–70) would exceed, and moved evals to the subscription.
- The agent under test runs with `--dangerously-skip-permissions` in a throwaway `$HOME`; run it only on a machine where you accept that. Why: nothing else isolates it on a native host.
- Don't edit `skills/`, `agents/`, `shared/`, `hooks/` or `.claude-plugin/` while a baseline runs. Why: the worktree is the live plugin for the whole run, and a mid-run edit makes the numbers describe no single revision. The runner re-checks HEAD and those paths after the last trial and marks the baseline `dirty: yes` if they changed.
- Stop a run with Ctrl-C in its terminal, not `kill` on the runner. Why: bash defers the runner's trap until the foreground trial exits, so a plain `kill` leaves the current trial running and spending. After a stop, a new run refuses for about 150 seconds on the harness's live-spend lock (`~/.quorum/live-spend.lock.d`). Why: the harness reclaims a dead run's lock only once its heartbeat is stale (5 × 30 s, `evals/src/campaign/locks.ts`).

## Design docs

Design docs live in `docs/castor/` (gitignored, local).
