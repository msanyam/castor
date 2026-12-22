# Migrating to castor

These steps are for the human to run. The plugin performs none of them.

Work through them in order and tick each box when it is done.

- [ ] **1. Install castor and initialise each repo.** Install the plugin (see the README), then run `/castor:castor-init` in each repo you want to use it in. Why: castor reads `.claude/castor.yaml` for the repo's commands, worktree setup and ship steps.
- [ ] **2. Uninstall superpowers.** Run `claude plugin uninstall superpowers --scope <user|project|local>` for every scope where it is installed. Why: castor carries the same bootstrap, so with both installed the session gets two.
- [ ] **3. Retire your own copies of skills castor now ships.** If you keep personal copies of an implement-feature skill, a feature-development or implementing-features skill, commit or pull-request skills, a resolve-pr-comments skill or a unit-test-writer agent, remove them, or rename them so they no longer shadow castor's.
- [ ] **4. Update your global `CLAUDE.md`.** Replace any Feature Development, Spec Reviewer gate or commit-exception blocks that name the old skills and agents with the castor names (`castor:implement-feature`, `castor:spec-review`, `castor:commit`, `castor:share-pr`).
- [ ] **5. Delete duplicates in your repos.** After you register each repo's own agents in `.claude/castor.yaml`, delete the repo-local skills, commands and agents that castor now provides.
- [ ] **6. Try it end to end.** Run one feature through `/castor:implement-feature`, post one review with `/castor:pr-review <PR_NUMBER>`, and run `/castor:improve-agents` once, checking that the draft PR it opens has at least two signals behind each edit. Why: this is the done-when check for the learn, build and review phases.
- [ ] **7. Optional: move repo rules into `.claude/castor/`.** Put per-agent rules for a repo in `.claude/castor/<agent>.md`, which castor's agents read before they start.
