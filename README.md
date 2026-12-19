# claude-pr-loop

Claude Code slash commands that review a change, fix what the review found,
re-review the fixes, and repeat until it's clean — each round in a fresh
context, driven by a workflow script that decides when to stop.

Works on **GitHub pull requests** and **GitLab merge requests**.

```
/pr-loop 512      # GitHub PR #512
/mr-loop 512      # GitLab MR !512
```

That's it. It reviews the change, pushes fix commits, re-reviews its own fixes,
and stops when nothing above `low` is left unresolved.

---

## Why this exists

Claude Code ships a `code-review` skill. In my use it caps how many findings it
returns per effort level, and when it trims, convention and structure findings
are the first to go. On a 60-file change that means most of what you'd actually
want flagged never reaches the author. (The exact caps aren't documented and may
change between versions — this is observed behaviour, not a published number.)

These commands remove the cap. The only thing that shortens the list is
deduplication — one comment per root cause, not one per occurrence.

The second problem is context. A single session that reviews a change, then
fixes it, then judges its own fixes, is grading its own homework with all its
earlier reasoning still in the window. It will find its own patch convincing. So
each round here runs in a **fresh subagent that reads only the change**, and the
decision to continue is made by the script from counts, never by the reviewer's
opinion of its own work.

## What's in here

| File | Role |
|---|---|
| `review/standard.md` | **The review standard.** What to look for, how to verify it, how to grade it. All four review commands read this one file. |
| `commands/pr-review.md` | Initial review. Shards the diff, runs up to four grouped finders and at least one verifier per shard (one agent working through it all inside `/pr-loop`), posts inline comments. |
| `commands/pr-address.md` | Fixes valid comments, rejects invalid ones with a reason. Replies with the commit SHA. Never resolves threads. |
| `commands/pr-rereview.md` | Verifies each fix against the code at that SHA, resolves what's genuinely fixed, reviews what the fixes broke. |
| `commands/pr-conflicts.md` | Merges the base branch into a conflicting PR and resolves by hand. Never rebases. The loop runs it before round 1 unless `pr-mergeable.sh` already reports the PR mergeable. |
| `commands/pr-loop.md` | Chains all of them via the workflow. |
| `commands/mr-*.md` | The GitLab five. Each reads its `pr-` twin and translates `gh` to `glab`; nothing about the review itself changes. |
| `workflows/pr-loop.js` | The loop engine, shared by both forges. Spawns one fresh subagent per role per round and decides when to stop. |
| `scripts/pr-unresolved-threads.sh` | Prints a PR's unresolved review threads as JSON. |
| `scripts/pr-wait-checks.sh` | Waits for CI on a PR's head commit: Dashboard's `pr wait` when available, else `gh run watch` on that commit's runs, where a run with every job skipped counts as no run yet, never as a pass. |
| `scripts/pr-mergeable.sh` | Prints MERGEABLE, CONFLICTING or UNKNOWN for a PR, or with `--forge gitlab` an MR, reading again while the forge is still working it out. The loop commands pass its word to the workflow. |
| `scripts/pr-ready.sh` | Marks a draft PR ready, refusing one that conflicts with its base so the base is merged while it is still a draft: reads `mergeable` with `pr-mergeable.sh` first, then marks ready with Dashboard's `pr ready` when available, else `gh pr ready`. |
| `scripts/pr-loop-state.sh` | Prints what `/pr-loop` reads before it starts: draft state, head branch, an open `Review loop started` comment left by a killed run, and whether the loop's account has reviewed since. |
| `scripts/mr-unresolved-threads.sh` | The same for a GitLab MR. |
| `scripts/gitlab-remote.sh` | Works out which remote is the GitLab one, for repos that keep GitHub on `origin` and GitLab on a second remote. |
| `install.sh` | Links all of the above into `~/.claude`, one file at a time, and copies the workflow. |
| `tests/`, `install.test.sh` | Self-checks for the workflow, the GitLab thread lister, the CI wait, the mergeable read, marking ready, the loop state and the install script. |

The review, re-review, address and conflicts commands work standalone. You don't need the loop to use them.

## Install

Requires [Claude Code](https://claude.com/claude-code) with workflows available,
`jq`, plus `gh` (authenticated) for GitHub and `glab` for GitLab.

```bash
git clone https://github.com/naeemba/claude-pr-loop.git
cd claude-pr-loop
./install.sh
```

`install.sh` symlinks each command into `~/.claude/commands/`, the standard into
`~/.claude/review/` and the helper scripts into `~/.claude/scripts/`. Links
point back at the checkout, so `git pull` updates them. Anything of yours
already in those folders stays; a real file where one of these goes is moved
aside as `<name>.backup-<timestamp>`. Re-running it also removes links to files
this checkout no longer has.

The workflow is **copied** into `~/.claude/workflows/`, not linked. The Workflow
tool follows a link to its target and refuses one outside what the session can
read, so a linked `pr-loop.js` fails in every project other than this checkout.
A copy does not follow `git pull`: **re-run `./install.sh` after pulling.**
`/pr-loop` and `/mr-loop` refuse to start while the copy differs from the
checkout. Each run replaces the installed copy; one you edited is moved aside as
`<name>.backup-<timestamp>` first. A copy is not a link, so the cleanup above
does not cover it: if the checkout renames or drops a workflow, delete the old
copy from `~/.claude/workflows/` by hand.

The paths matter: the commands read `~/.claude/review/standard.md` by name, and
the workflow reads the command files out of `~/.claude/commands`.

**Why not a Claude Code plugin?** A plugin can ship commands and workflows, but
its commands are always namespaced — `/claude-pr-loop:pr-loop`, never `/pr-loop`
([plugin components](https://code.claude.com/docs/en/plugins/components.md)).
Plain user commands keep the short names, and the command files keep reading
each other at fixed paths.

Then, from inside any repo:

```
/pr-review 512      # review only
/pr-address 512     # fix the open comments
/pr-rereview 512    # verify the fixes, resolve the threads
/pr-conflicts 512   # merge the base in if it conflicts
/pr-loop 512        # all of the above, on repeat
```

and the `mr-` five for GitLab.

## Configuration

Everything is optional. Environment variables go in the `env` block of
`~/.claude/settings.json`, so every session and subagent sees them.

| Setting | Default | What it does |
|---|---|---|
| `PR_LOOP_CARD_SCRIPT` | unset | Path to an executable that files one card on your project board; a leading `~/` is fine. When set, each out-of-scope finding also becomes a card — the flags it is called with are in the "Out-of-scope findings" section of `review/standard.md`. Unset, the review files the follow-up issue only and says so. |
| `GITLAB_REMOTE` | found | The git remote that is the GitLab one. Normally worked out by `gitlab-remote.sh`. |
| workflow options | see [Options](#options) | Per run: `/pr-loop {"pr": 512, "stopAt": "nit"}`. |

### Models per role

| Role | Runs | Model and effort |
|---|---|---|
| Review, re-review rounds | `/pr-review`, `/pr-rereview` | `opus`, high — pinned, so a cheaper session can't downgrade the rounds that decide what's wrong. `reviewModel` or `model` overrides. |
| Fix rounds | `/pr-address` | The session's own model and effort. `fixModel` or `model` overrides; a pinned model runs at low effort. |
| Conflict step | `/pr-conflicts` | The session's own. `conflictsModel` or `model` overrides; a pinned model runs at low effort. |
| Standalone `/pr-review`, `/pr-rereview` | frontmatter | `opus`, high — pinned: it beats the session's `--model`. For another model, run `/pr-loop` with `reviewModel` or `model` — the whole loop, so its fix rounds commit and push to the branch. |
| Standalone `/pr-address`, `/pr-conflicts` | — | The session's own, as in the loop. |
| Finders inside a standalone review | `review/standard.md` | Correctness and security/performance on `opus`; patterns, structure, names, reuse, second entry points, layout and tests on `sonnet`. Verifiers on `opus`. |
| `/pr-loop` itself | — | The session that typed it. |

The same holds for the `mr-` commands.

## GitLab

`/mr-loop` runs the same `workflows/pr-loop.js` with `forge: "gitlab"`. That one
argument swaps which command files each round executes and which script lists the
open threads. Rounds, counts, the severity floor and every stopping rule are
identical.

Two practical differences:

**The number is the MR's project-scoped `iid`** — the `!123` a human sees, not
the global id.

**The GitLab remote is found, not assumed.** Plenty of repos keep GitHub on
`origin` and GitLab on a second remote. `gitlab-remote.sh` picks the one whose
URL actually says gitlab, and exports the host and the URL-encoded project path
that every `glab api` call needs. Guess wrong and a review posts nothing, or a
fix pushes to a mirror the merge request can't see. Set `GITLAB_REMOTE` yourself
to override it.

`/mr-loop` checks `glab auth status --hostname "$GITLAB_HOST"` once before
starting. The `--hostname` is what makes that a real check — bare `glab auth
status` reports on every host it knows, so being logged in to `gitlab.com` prints
green while a self-hosted host behind a dropped VPN is the thing actually
failing.

## How the loop decides to stop

`pr-loop.js` runs up to 6 rounds. After each review round it asks the subagent
for counts, then decides for itself:

- **`conflicts-unresolved`** — the conflict step found a conflict it would not
  guess at and left it open. No round ran; a person has to pick a side.
- **`converged`** — zero unresolved threads. Done.
- **`floor-addressed`** — everything left is at or below the severity floor
  (default `low`). The final fix round still runs and takes that tail; what
  doesn't run is another re-review to check it. Verifying a nit costs a review +
  fix agent pair, which is more than the nit is worth.
- **`stopped-at-floor`** — nothing above the floor, and nothing a fix round could
  touch either: every remaining thread is waiting on a person.
- **`waiting-on-person`** — a fix round fixed and rejected nothing, and every
  thread it had left needs access it lacks: an API key, a sign-in, a service.
  They are in `blockedOnHuman`, with what each needs.
- **`no-progress`** — a fix round neither fixed nor rejected anything. Usually
  the only threads left are a human's comments that a previous round already
  answered and deliberately won't re-argue.
- **`max-rounds-hit`** — 6 rounds elapsed.
- **`agent-error`** — a round's agent failed three times. The result still
  lists every commit earlier rounds pushed.

Five details that matter more than they look:

**An untagged thread always counts as above the floor.** A teammate's plain
comment carries no severity tag, and it must never be the thing that ends the
loop just because nobody labelled it.

**A thread waiting on a person doesn't count at all.** Someone else raised it,
and the last comment on it is a reply from our side — the ball is in their court.
Left in the count, it spawns a fix agent with nothing to do every remaining
round. Every status reports these separately in `blockedOnHuman`. A thread whose
last comment is *theirs* is not blocked: it's a finding, and the fix round owns
it.

A thread a fix round cannot close without access it lacks counts as waiting on a
person too. The fix round lists it in `needsAccess`, and every later re-review
is told to file it under `blockedOnHuman`, so the loop stops on it instead of
re-reviewing it every round. A later fix round that fixes or rejects it takes
the mark off again.

**Every fix round says what it did, one line per thread.** Its `history` entry
carries `findings`: path, severity, what the thread asked, and either the commit
that fixed it or why it was rejected. Its `addressed` and `rejected` counts are
counted from those lines, so the two can never disagree. Each line is clipped
to keep the result short; the full text stays on the thread.

**Convergence is derived, not self-reported.** The subagent reports raw counts —
how many comments it posted, how many threads the script printed. Whether that
means "clean" is computed by the workflow. A reviewer that could declare its own
work finished would.

**The last commits of a run get a check, not a review.** When the run ends on a
fix round that pushed something (the floor pass, or the last round before
`maxRounds`), one fresh agent checks only those commits against the threads they
answer, and never fixes. If it rejects one — it broke something, changed
behaviour beyond the finding, or didn't fix it — the loop `git revert`s it
(never a force-push), reopens its threads and lists them in `blockedOnHuman`
for a person. It can't start another fix round, so there's nothing after it to
check in turn. A last round that pushed nothing skips it.

Because the floor makes severity load-bearing, a mislabelled finding has a real
cost: tag something `low` that's really `medium` and it gets fixed in that last
round, with only the check-only pass behind it. That's a deliberate trade — it
buys you roughly a round per run. Raising `stopAt` raises what lands there,
which is why the default is `low`.

### Options

Pass an object instead of a bare number:

| Option | Default | What it does |
|---|---|---|
| `stopAt` | `low` | The severity floor. `nit` only stops on a fully clean change. |
| `maxRounds` | `6` | The round cap. |
| `startAt: "rereview"` | — | Begin round 1 with `/pr-rereview`. For a change whose findings were already fixed elsewhere, or a loop killed partway (see below): without it, round 1 reviews the fixed head from scratch and the fix agent burns itself replying to duplicates it just made. |
| `worktree: true` | — | Run every round's agent in its own git worktree, so the loop never touches the branch you have checked out. |
| `model` | — | One model for review, fix and conflicts together. Each per-stage option below beats it. |
| `reviewModel` | `opus` | Model for review rounds and the final check. `null`, `"session"` or `"inherit"` puts them on the session's model and effort. |
| `fixModel` | `inherit` | Model for fix rounds and the final check's revert. |
| `conflictsModel` | `inherit` | Model for the conflict step. |
| `reviewSkills: true` | — | Give review, re-review, conflicts and the final check the Skill tool. Without it they run with `disallowedTools: ['Skill']`, which drops the whole skills listing (several thousand tokens, more with many plugins installed) from each of their prompts; fix rounds and the final check's revert always keep the tool. For a command file that comes to need a skill in one of those rounds. |
| `extraRules` | — | A string of rules for this run, appended to every agent's prompt and winning over the command files where they differ, never over the loop's own limits (a check that never fixes, never starting the loop, no attribution): the diff's scope, "never rebase", how to run the tests. Use it instead of copying or patching `pr-loop.js`. |
| `forge: "gitlab"` | `github` | Set by `/mr-loop`. Not optional there. |
| `mergeable` | — | The word `pr-mergeable.sh` printed, passed by both loop commands. `MERGEABLE` skips the conflict agent; anything else runs it. |

### Resuming a killed loop

The pull request is the loop's state: its commits and its open threads. A loop
killed partway leaves it a draft with a `Review loop started` comment and no
`Review loop finished`. Run `/pr-loop <n>` again: it sees that pair and passes
`startAt: "rereview"` itself, so round 1 verifies the fixes already pushed and
reviews the change as a whole. If the loop's account posted no review after the
killed run started, round 1 reviews from scratch instead. If the run was killed
while round 1 was still posting its comments, run `/pr-review <n>` by hand
before resuming: the resume only re-reviews, so the unposted findings are never
looked for. The started comment records whether the PR was ready, so the
resume marks it ready again at the end. `/mr-loop` posts no such comments, so
on GitLab pass `startAt: "rereview"` yourself.

The Workflow tool's `resumeFromRunId` is not the way back. It replays cached
calls only while `pr-loop.js` is unchanged between the two runs: a prompt edited
in between, by hand or by a reinstall, reruns everything from the first changed
call. Don't patch the installed copy to add a rule for one run either; that is
what `extraRules` is for.

### Conflicts first

Before round 1, the command asks the forge with `pr-mergeable.sh` whether the
change conflicts with its base. If the forge says it merges cleanly, no agent
starts. Otherwise one agent asks again, and if it conflicts, it merges the base
in — never a rebase, which would drop every inline thread — resolves by hand,
runs the repo's checks and pushes. The rounds then review the merge like any
other commit. If it can't tell which side wins, it aborts and the run stops with
`conflicts-unresolved`.

## The review

`pr-review` reads the changed line count per file and packs it into shards of
about 800 changed lines along real seams (schema, repository, logic, routes,
components, tests). Each shard gets up to four finder agents — the angles are
grouped so the same code isn't read ten times — and at least one verifier. A big change
gets several shards, not one agent skimming everything. It prints the agent count
first and asks before going over 60.

Inside a `/pr-loop` round there is no fan-out: a subagent can't launch agents, so
the round works through the shards and groups itself and says so.

The angles, all of them in `review/standard.md`:

1. **Correctness** — bugs, missing guards, stale state, checks dropped during a
   move or extraction, setup/teardown asymmetry in tests.
2. **Existing patterns** — find the closest existing feature of the same kind,
   name it as the reference, flag every divergence. *Precedent is not a defence*:
   if the change copies a pattern that's itself wrong, flag both.
3. **Structure & layering** — query code in the repository, orchestration in
   logic, HTTP in the handler. One entity per dao/schema file.
4. **Frontend layout & shared primitives** — where components live, form controls
   through the project's own wrappers, no hardcoded in-app URLs.
5. **Names in full, comments that say why** — `documentKind`, not `dk`; every
   comment line the change adds or edits is listed and held to
   `~/.claude/rules/comments.md`, which lives in your dotfiles, not here.
   Without it, the repo's own `CLAUDE.md` comment rule applies, or the review
   says comments went unchecked. The fix rounds write comments to the same
   rule.
6. **Test value, not test count** — for every touched test, what breaks if you
   delete the assertion? "Tests added" is not coverage.
7. **Reuse, simplification, dead code** — derivable state, copy-paste with
   variation, a dependency added for what five lines already do.
8. **Security** — input reaching a query, a shell, a path or the DOM;
   authorisation and not just authentication; secrets and leakage; missing limits
   on anything reachable without a login. Name the request that gets through, not
   the category.
9. **Performance on the paths the change adds** — a query per item, unbounded
   reads, work repeated every render or request, long work inline in a handler.
   Only what the diff introduces; not micro-optimisation.
10. **A second entry point** — a new skill, command, prompt or module doing
    the job of one that exists, so the two have to be kept in step by hand.

Candidates are merged by root cause, then each shard's **verifier agent** returns
CONFIRMED, PLAUSIBLE or REFUTED for each one against the repo as it actually stands. REFUTED gets
dropped. This is what stops the review inventing a violation of a convention the
repo doesn't have.

### Severity

Every comment opens with a tag: `blocker`, `high`, `medium`, `low`, `nit`.

Severity is **reachability × blast radius** — never how subtle the bug was or how
much the reviewer wants it fixed. A clever bug on a dead path is `low`. Anything
above `medium` has to name the input or sequence that reaches it in the comment
itself; a `blocker` with no concrete path is a `medium` oversold.

Severity orders the list. It never shortens it.

### Scope

Every finding is marked in-scope or out-of-scope. Out-of-scope means the problem
predates the change and the change didn't make it worse — it still gets posted,
but it's collected into one follow-up issue instead of being fixed here. "The
rest of the repo doesn't follow the new convention yet" is always out-of-scope;
introducing a convention doesn't oblige a change to sweep the codebase.

Out-of-scope findings then leave the review: one issue holding all of them as the
digest, and — when `PR_LOOP_CARD_SCRIPT` is set — one board card each as the
work queue. The fix rounds never touch them.

## Things you'll probably want to change

**Angles 3 and 4 are written for a specific stack** — Next.js-style
`src/features/<feature>/components/`, one Drizzle `pgTable` per schema file, a
`components/form` wrapper layer, dao/repository/logic/route layering. That
specificity is the point: a review that says "follow good structure" finds
nothing. Rewrite those two sections of `review/standard.md` for your own layout —
that's the main edit this repo expects you to make.

**`pr-loop.js` injects a `NO_ATTRIBUTION` instruction** telling every subagent
not to mention AI tooling in commits or replies. That's a personal preference.
Delete the constant and its two uses if you'd rather have AI-authored commits
labelled as such.

**`pr-address` never resolves threads, by design.** The fixer replies with a
commit SHA and leaves the thread open; only `pr-rereview` resolves, and only
after opening the file at that SHA and checking. An unverified "fixed"
disappearing from the unresolved list looks identical to a verified one.

**Report-only mode.** The review commands take a `REPORT-ONLY` instruction —
they post nothing, open no issue, resolve nothing, and return the findings
instead. Useful for a dry run on someone else's change.

## Cost

The loop is not cheap. Standalone, a review is up to four finders plus at least one verifier
per shard (one per ~15 candidates). Inside `/pr-loop` each round is one review agent followed by one fix
agent. A large change over several
rounds is a lot of tokens. Run `/pr-review` on its own first to see what you're
in for before reaching for `/pr-loop`.

## Tests

```bash
node --test tests/pr-loop.test.js
./install.test.sh
tests/mr-unresolved-threads.test.sh
tests/pr-wait-checks.test.sh
tests/pr-mergeable.test.sh
tests/pr-ready.test.sh
tests/pr-loop-state.test.sh
```

None of them need a network, `gh` or `glab`.

## License

MIT
