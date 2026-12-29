# stale-verdict.jq: the facts JSON from stale-scan on stdin, the report on stdout.
# An item is a candidate only with evidence and no blocker; every doubt keeps it,
# except that a missing gh or lsof, a non-GitHub origin, a failed closed-PR
# listing and a listing at its limit only warn. Why: gh and lsof are optional.
# Command strings quote each value with @sh. Why: git allows $, ( and backticks
# in branch names, and the caller runs the strings as they are.

def protected_name($facts):
  . as $name
  | test("^(main|master|trunk|develop|dev|staging|stage|production|prod|qa|uat)$|^(release|hotfix)/")
    or $name == $facts.base
    or any($facts.protected[]; . == $name);

# A stash is a branch's when its message names it, or it was made on one of the
# branch's own commits. Why both: a renamed branch leaves the old name behind.
def stashed($stashes):
  . as $branch
  | any($stashes[];
      . as $stash
      | ($stash.message
          | startswith("WIP on \($branch.name): ") or startswith("On \($branch.name): "))
        or any($branch.own_commits[]; . == $stash.base_sha));

def merged: if .on_comparison and (.first_parent | not) then ["merged"] else [] end;

# No commit, reflog entry or chat activity for `days`: $times holds the latest of each.
def idle($facts; $times):
  if $facts.now - ($times | max) >= $facts.days * 86400 then ["idle"] else [] end;

def check_blockers: if .check_failed != [] then ["check-failed"] else [] end;
def check_notes: [.check_failed[] | "check failed: \(.)"];
# unsaved is 0 for a worktree with a branch: its branch counts the commits.
def unsaved_blockers: if .unsaved > 0 then ["unsaved-commits"] else [] end;

# What a worktree's own files, state and processes block, apart from its branch.
def worktree_blockers($now):
  check_blockers + unsaved_blockers
  # created_at is 0 for the main checkout and a missing worktree: never recent.
  + (if $now - .created_at < 86400 then ["recent"] else [] end)
  + (if .main then ["main-checkout"] else [] end)
  + (if .current then ["current-worktree"] else [] end)
  + (if .locked then ["locked"] else [] end)
  + (if .dirty then ["dirty"] else [] end)
  + (if .hidden_edits != [] then ["hidden-edits"] else [] end)
  + (if .ignored != [] then ["ignored-files"] else [] end)
  + (if .nested_repos != [] then ["nested-repo"] else [] end)
  + (if .worktree_refs != [] then ["unsaved-commits"] else [] end)
  + (if .operation != null then ["operation-in-progress"] else [] end)
  + (if .in_use then ["in-use"] else [] end);

def worktree_notes:
  check_notes
  + [(.hidden_edits[] | "hidden edit: \(.)"),
     (.ignored[] | "ignored file: \(.)"),
     (.nested_repos[] | "nested repository: \(.)"),
     (.worktree_refs[] | "ref of this worktree only: \(.)")]
  + (if .has_reflog then [] else ["no-reflog"] end);

def judge($evidence; $blockers; $notes):
  ($blockers | unique) as $blockers
  | (if $blockers == [] and $evidence != [] then {verdict: "candidate", reasons: $evidence}
     elif $blockers == [] then {verdict: "keep", reasons: ["no-evidence"]}
     else {verdict: "keep", reasons: $blockers}
     end)
    + {notes: $notes};

def removal($command): if .verdict == "candidate" then $command else null end;

. as $facts

# A branch's own evidence and blockers, which its worktree takes too.
| (reduce $facts.branches[] as $branch ({};
    [$facts.worktrees[] | select(.branch == $branch.name)] as $checkouts
    # upstream-gone is judged only for a branch of origin.
    | ($branch.upstream != null and $branch.upstream_remote == "origin"
       and ($branch.upstream | startswith("refs/") | not)) as $on_origin
    | .[$branch.name] = ($branch | {
        evidence: (merged
          + (if .content_in_base then ["squash-merged"] else [] end)
          + (if .pr_merged then ["pr-merged"] else [] end)
          + (if .pr_closed then ["pr-closed"] else [] end)
          + (if $on_origin and $facts.remote_heads != null
               and (any($facts.remote_heads[]; . == $branch.upstream) | not)
             then ["upstream-gone"] else [] end)
          + idle($facts; [.last_at, ($checkouts[] | .last_at, .chat_at)])),
        # These three waive the commit count only, not a ref under refs/worktree.
        blockers: (check_blockers
          + (if .content_in_base or .pr_merged or .pr_closed then [] else unsaved_blockers end)
          + (if any($facts.prs.open[]; . == $branch.name or . == $branch.upstream)
             then ["open-pr"] else [] end)
          + (if .name | protected_name($facts) then ["protected-branch"] else [] end)
          + (if any($checkouts[]; .current) then ["current-worktree"] else [] end)
          + (if any($checkouts[]; .main) then ["main-checkout"] else [] end)
          + (if stashed($facts.stashes) then ["stash"] else [] end)
          + (if any($facts.worktrees[]; .operation_branch == $branch.name)
             then ["operation-in-progress"] else [] end)),
        notes: (check_notes
          + (if any(.has_reflog, $checkouts[].has_reflog; not) then ["no-reflog"] else [] end)
          + (if .upstream != null and ($on_origin | not)
             then ["upstream \(.upstream) is not a branch on origin; upstream-gone not checked"]
             else [] end))
      }))) as $branches

| [ $facts.worktrees[]
    | . as $worktree
    # A missing directory is an orphan: its branch blocks the branch, not this entry.
    | (if .missing
       then {evidence: ["directory-missing"], blockers: [],
             notes: ["directory missing: it may have been moved or be on a disk that is not mounted"]}
       elif .branch == null
       then {evidence: (merged + idle($facts; [.last_at, .chat_at])), blockers: [], notes: []}
       else $branches[.branch] // {evidence: [], blockers: [], notes: []}
       end) as $head
    | (if .missing then "orphan" else "worktree" end) as $kind
    | judge($head.evidence;
        $head.blockers + worktree_blockers($facts.now);
        ($head.notes + worktree_notes) | unique)
    | . + {
        kind: $kind,
        id: "\($kind):\($worktree.path)@\($worktree.sha[0:12])",
        name: ($worktree.path | split("/") | last),
        path: $worktree.path,
        sha: $worktree.sha,
        branch: $worktree.branch,
        conductor: $worktree.conductor,
        requires: null,
        # An orphan has no directory to run in. Never `worktree prune`: it drops
        # every missing entry, kept and unapproved ones too.
        tip_check: (if $worktree.missing then @sh "git -C \($facts.repo) worktree list --porcelain"
                    else @sh "git -C \($worktree.path) rev-parse HEAD"
                    end),
        # The same read as in stale-scan's present_facts, flags included. Why:
        # this may be the last check before the work is removed.
        status_check: (if $worktree.missing then null
                       else (@sh "git -C \($worktree.path) --no-optional-locks status ") + $facts.status_args
                       end),
        restore: (if $worktree.branch == null then null
                  else @sh "git -C \($facts.repo) branch \($worktree.branch) \($worktree.sha)"
                  end)
      }
    # Conductor archives its own: git would leave it listing a workspace with no directory.
    | .command = if .conductor then null
                 else removal(@sh "git -C \($facts.repo) worktree remove \($worktree.path)")
                 end
  ] as $worktrees

| [ $facts.branches[]
    | . as $branch
    | $branches[.name] as $own
    | [$worktrees[] | select(.branch == $branch.name)] as $checkouts
    | judge($own.evidence;
        $own.blockers + (if any($checkouts[]; .verdict == "keep") then ["worktree-kept"] else [] end);
        $own.notes)
    | . + {
        kind: "branch",
        id: "branch:\($branch.name)@\($branch.sha[0:12])",
        name: $branch.name,
        path: null,
        sha: $branch.sha,
        conductor: false,
        requires: $checkouts[0].id,
        tip_check: @sh "git -C \($facts.repo) rev-parse --verify \("refs/heads/" + $branch.name)",
        status_check: null,
        restore: @sh "git -C \($facts.repo) branch \($branch.name) \($branch.sha)"
      }
    | .command = removal(@sh "git -C \($facts.repo) branch -D \($branch.name)")
  ] as $branch_items

| {
    repo: $facts.repo,
    base: $facts.base,
    days: $facts.days,
    warnings: $facts.warnings,
    items: ([$worktrees[] | del(.branch)] + $branch_items
      | sort_by({orphan: 0, worktree: 1, branch: 2}[.kind], .name, .id))
  }
