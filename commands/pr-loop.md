---
description: Run the full PR review -> fix -> re-review chain with fresh-context subagents (up to 6 rounds). Subagents push commits autonomously.
argument-hint: <pr-number>
---

Run the PR review/fix/re-review loop for PR #$ARGUMENTS.

Before anything else, check the installed workflow copy is current. It is a
copy, not a link, so a `git pull` in the checkout leaves it running old code
next to new command files:

    checkout=$(dirname "$(dirname "$(readlink ~/.claude/commands/pr-loop.md)")") && cmp -s "$checkout/workflows/pr-loop.js" ~/.claude/workflows/pr-loop.js

If it fails, stop and tell the user to re-run `./install.sh` in the checkout.

## Mark the PR while the loop runs

The PR says on its own page whether a loop is running, and CI waits for the
loop instead of running on every fix push. Comments only inform; no workflow
listens to them. The gate is the draft flag the CI workflows already skip on.

Before calling the Workflow tool:

1. In one Bash call, run `~/.claude/scripts/pr-mergeable.sh $ARGUMENTS` and

       gh pr view $ARGUMENTS --json isDraft,headRefName,comments,reviews --jq '[.comments[] | select(.body | test("^Review loop (started|finished)"))] as $m | ($m | map(.body | startswith("Review loop finished")) | rindex(true) // -1) as $f | $m[$f+1:] as $open | .isDraft, .headRefName, (if ($open | length) == 0 then "none" else ($open[0].body | split("\n")[0]) end), (if ($open | length) == 0 then "none" elif any(.reviews[]; .submittedAt > $open[0].createdAt) then "reviewed" else "unreviewed" end)'

   Remember whether it was a draft, and the script's one word (MERGEABLE,
   CONFLICTING or UNKNOWN) for `mergeable` in the Workflow args. If the script
   failed, pass no word. If the third line starts `Review loop started`, an
   earlier loop was killed partway: this run is its resume (see below), and
   whether the PR was a draft comes from that line, not from `isDraft` — a
   line naming no state counts as a draft.
2. If it was not a draft: `gh pr ready $ARGUMENTS --undo`. Do not cancel runs
   already going: one in progress finishes on a stale head, which does no harm.
3. Post `gh pr comment $ARGUMENTS --body "Review loop started (PR was ready).
   Fix commits land here while it runs; CI waits until it finishes."`, with
   `(PR was a draft)` in place of `(PR was ready)` if it was a draft.

After the workflow returns, whatever its status:

4. Post a comment headed `Review loop finished: <status>`, with the rounds run,
   findings addressed and rejected, the commits from `commitShas`, the final
   check's outcome (see Final check below), and any `floorThreads` or
   `blockedOnHuman` left open.
5. If step 1 found it ready, `~/.claude/scripts/pr-ready.sh $ARGUMENTS`, never
   `gh pr ready` itself. That fires `ready_for_review`, and CI runs once on the
   final commit. Exit 2 means it conflicts with its base: merge the base in
   while it is still a draft, as `/pr-conflicts` does, push, and run the
   script again; if that merge aborts, leave it a draft and say so. If it was
   a draft before the loop, leave it a draft. To wait for that run, start
   `~/.claude/scripts/pr-wait-checks.sh $ARGUMENTS` as a background Bash call
   (`run_in_background`) and carry on until it reports back; its last line is
   the outcome. Never a `sleep` before it, and never repeated hand polls.

## Resuming a killed loop

If the session dies or the loop is stopped mid-run, the PR is left a draft with
a "started" comment and no "finished" one. That pair is the signal, and the PR
is the loop's whole state: its commits and its open threads. To resume, run
`/pr-loop <n>` again. When step 1 finds the pair and its fourth line is
`reviewed`, pass `startAt: "rereview"` unless the invocation names a `startAt`
itself: round 1 then verifies the fixes already pushed, resolves their threads
and reviews the change as a whole, instead of posting the open findings again
as duplicates. On `unreviewed` the killed run never posted a review, so round 1
runs as a normal review.

Prefer this to the Workflow tool's `resumeFromRunId`, which reruns everything
from the first prompt `pr-loop.js` changed between the runs. Never patch
`pr-loop.js` to resume.

Call the `Workflow` tool with:
- `scriptPath`: the ABSOLUTE path to `pr-loop.js` — your home directory followed
  by `/.claude/workflows/pr-loop.js`. The Workflow tool does not expand `~`.
- `args`: `{ "pr": "$ARGUMENTS", "mergeable": "<word from step 1>" }`, plus
  any of these the invocation asks for:
  - `stopAt` — the severity floor the loop stops at, default `low` (see below)
  - `maxRounds` — the round cap, default 6
  - `startAt: "rereview"` — begin round 1 with `/pr-rereview` instead of
    `/pr-review`. For a PR whose findings were already fixed in another session
    or by hand: without it, round 1 reviews the fixed head from scratch, posts
    findings that are already dead, and round 1's fix agent burns itself
    replying to the duplicates it just made.
  - `worktree: true` — run every round's agent in its own git worktree, so the
    loop never touches the branch checked out in the working copy. Use it when
    you want to keep working while the loop runs.
  - `model` — one model for every round: review, fix and conflicts. To run
    the whole loop on one model, pass this rather than the three below.
  - `reviewModel` / `fixModel` / `conflictsModel` — the model (and, with it,
    the effort) each kind of round runs at. Each beats `model`, which beats
    the round's default. `reviewModel` defaults to `opus` at high effort and
    stays pinned so a cheaper parent session cannot quietly downgrade the only
    rounds deciding what is wrong with the code. `fixModel` and
    `conflictsModel` default to `inherit` — same model and effort as the
    session that typed `/pr-loop`. Pass an explicit tier (`sonnet`, `opus`, …)
    to pin those rounds, at low effort; pass `null`, `"session"` or
    `"inherit"` for `reviewModel` to put review on the session too. This
    command file itself has no `model`/`effort` frontmatter and always runs on
    the session that typed `/pr-loop`. Conflicts takes its model from
    `conflictsModel`; review, re-review and the final check from
    `reviewModel`; fix and the final check's revert from `fixModel`. A forced
    subagent model (`CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1`) beats all of these,
    so the log's `asked: model=…` is the request, not the model that ran. The
    `model:` values in the script's `meta` block are display labels; no agent
    reads them, so editing them changes no model that runs, and they can show
    a default the run overrode.
  - `reviewSkills: true` — give review, re-review, conflicts and the final
    check the Skill tool. By default they run without it, which keeps the
    whole skills listing (several thousand tokens, more with many plugins
    installed) out of each of their prompts; none of their command files
    names a skill. Fix rounds and the revert always keep
    it. Pass it only when one of those command files comes to need a skill.
  - `extraRules` — a string of rules for this run only, appended to every
    agent's prompt and winning over the command files where they differ,
    never over the loop's own limits (a check that never fixes, never starting
    the loop, no attribution): the
    diff's scope when the PR targets another feature branch, "never rebase",
    how to run the tests, a known type error to leave alone. Pass it in `args`
    as one string, newlines included.

Never copy, patch or edit `pr-loop.js` for one run: anything a run needs that
these arguments cannot say belongs in the script, for every run.

This is explicit user opt-in for multi-agent orchestration — they invoked this slash command.

The workflow runs one fresh-context subagent per role per round (review in round 1, re-review after, then fix), looping until a review round leaves zero unresolved threads on the PR, only threads at or below the severity floor remain (one last fix pass, then stop), a fix round makes zero progress, or 6 rounds elapse. It also ends before any round starts when the conflict step leaves a conflict open (see Conflicts below).

## Review dimensions

The review and re-review rounds execute the `/pr-review` and
`/pr-rereview` command bodies verbatim — correctness first, then existing
patterns, structure and layering, frontend layout, naming, test value, and
reuse, deduplicated to one comment per root cause. The dimensions live in
`~/.claude/review/standard.md`, which those command bodies read; do not restate
them here.

## Severity

Every posted finding opens with a bold severity tag —
`blocker` / `high` / `medium` / `low` / `nit`. The full scale and the rules
against inflation live in `~/.claude/review/standard.md`; the re-review
specifics live in the `/pr-rereview` command body. Every round's subagent reads
and executes both verbatim. Do not restate or reinterpret the scale here.

Three things are specific to the loop:

- **The loop stops once only a `low`/`nit` tail is left — after fixing it.** That
  round's fix agent still runs and addresses the tail; what does not run is
  another re-review to check it. Verifying a nit costs a review + fix agent pair,
  which is more than the nit is worth. The floor is `stopAt` (default `low`);
  pass `stopAt: 'nit'` to only stop on a fully clean PR. A `blocker` still never
  stops the loop early — the floor is a bottom, not a priority order.

  Raising `stopAt` above `low` raises what that last round handles, with only
  the check-only pass behind it. `stopAt: 'medium'` means a `medium` finding —
  a route that checks a session exists but never checks it owns the row — gets
  fixed in a small diff with no re-review behind it. The default is `low` for
  that reason.

  The trade: the last commits of a run get no re-review round behind them,
  only the check-only pass below. The final fix agent is told it is last and
  told to reject anything it cannot fix safely in a small diff.
- **An untagged thread always counts as above the floor.** A human reviewer's
  plain comment carries no tag, and it must never be the thing that ends the loop.
  Every round classifies ALL unresolved threads, not just the ones it posted.
- **A thread waiting on a person does not count at all.** Someone else raised it,
  and the last comment on it is a reply from our side, so the ball is in their
  court. Left in the count, it spawns a fix agent with nothing to do every
  remaining round. The review round reports these in `blockedOnHuman` and the loop
  subtracts them. A thread whose last comment is theirs is NOT blocked: it is a
  finding, and the fix round owns it.
- **A thread the fixer cannot close without access is waiting on a person too.**
  When a fix round reports a thread in `needsAccess` (an API key, a sign-in, a
  service it cannot reach), the loop marks it waiting on a person and tells every
  later re-review to list it in `blockedOnHuman`, so it no longer holds the loop
  above the floor. A later fix round that fixes or rejects it after all takes
  the mark off, so the next re-review checks it. A fix round that fixed and
  rejected nothing, and whose every remaining thread is one of these, ends the
  run as `waiting-on-person`, with no re-review. With any other thread still
  open it ends as `no-progress`.

Because the floor makes severity load-bearing, a mislabelled finding now has a
cost: tag `low` something that is really `medium` and the loop fixes it in the
final round, in a small diff with only the check-only pass behind it. That is
the trade being made deliberately — it buys a round per run.

## Final check

When the run ends on a fix round that pushed commits — the floor pass, or the
last round before `maxRounds` — one fresh agent checks only those commits,
against the threads that round says they fixed. It runs tests and checks, and
it never fixes, replies or pushes. A last round that pushed nothing skips it.

- **Accepted:** the run ends as it would have.
- **Rejected** — it broke something, changed behaviour beyond the finding, or
  did not fix it: a second agent reverts the commit with `git revert` (never a
  reset or force-push), replies on its threads, and reopens any that are
  resolved. Those threads join `blockedOnHuman`, marked reverted or, if the
  revert conflicted, still on the branch.

- **No verdict:** a commit the check returned no verdict for was never judged.
  It stays on the branch, listed as unverified, not counted as accepted. A
  verdict on a sha outside the round is dropped and never reverted.

That last fix round is told it is last, at the floor and at `maxRounds` alike,
and asked for one commit per thread, so a rejected commit is reverted without
taking a sound fix down with it.

The check cannot start another fix round, so nothing after it needs checking
in turn. The result carries `finalCheck`: `null` when skipped, `verdicts: null`
when the check agent failed (the commits stay unverified — say so), otherwise
shas only: `checked` (every commit given), `rejected`, `unverified` (no verdict
came back — say so) and, when any were rejected, `reverted` (revert commits
that reached the branch) and `notReverted` (rejected commits still on it). The
reasons are in `blockedOnHuman`.

## Conflicts

Before the first review, the loop needs to know whether the PR conflicts with
its base branch. When the `mergeable` word from step 1 is MERGEABLE, the forge
has already said it does not, and no agent starts. Any other word, or none, and
one agent asks the forge again; if it conflicts, the agent merges the base
branch in and resolves the conflicts by hand. The rounds then review and fix the
merged code, so the merge commit never lands on the branch with no review behind
it.

The rules for that merge live in `pr-conflicts.md` — merge never rebase, keep
both sides, abort rather than guess. Do not restate them here.

If the agent aborts and leaves a conflict open, the run stops there with status
`conflicts-unresolved` and no rounds. A person has to pick a side first, and
reviewing code that is about to change wastes every round.

The base branch keeps moving while the rounds run. A long run can still end on a
PR that conflicts again. The loop does not check a second time.

> NOTE: the per-round subagent prompts live in `~/.claude/workflows/pr-loop.js`
> and execute the `/pr-review`, `/pr-rereview`, `/pr-address` and `/pr-conflicts`
> command bodies verbatim. Keep the script and these command files in sync when
> either changes.

Summarize from the returned result alone: `history` holds counts per agent,
and each fix entry's `findings` one line per thread that round fixed or
rejected — `path:line — [severity] — what it asked — addressed in <sha>` or
`… — rejected: <why>`. `commitShas` holds every commit. Do not open the task
output files.

When the workflow returns, summarize:
- Final status (`conflicts-unresolved` / `converged` / `floor-addressed` / `stopped-at-floor` / `waiting-on-person` / `no-progress` / `max-rounds-hit` / `agent-error`)
- Number of rounds run
- The commits pushed, from `commitShas`. On `agent-error`, lead with these:
  they are on the branch, and the round meant to review them never ran.
- What each fix round did, from its `findings` lines

`floor-addressed` is the normal quiet ending: only a tail at or below `stopAt`
was left — name the actual floor from the result, since it may be higher than
the `low` default — the final fix pass took it, and no re-review followed. List
every thread in `floorThreads` — path, line, tag, what it asks for — and mark
the ones the last `history` entry's `findings` mark rejected as rejected,
with the reason given there. Those are still open. Give that entry's
`addressed`/`rejected` too: if both are zero, the final round did nothing and
every thread on the list is untouched — say that outright. Then give the
final check's verdict on those commits from `finalCheck`, naming any it
reverted, any it rejected but could not revert, and any left unverified.

`stopped-at-floor` now means only the narrow case: nothing above the floor and
nothing a fix round could touch either — every remaining thread is waiting on a
person. Nothing was left unfixed by choice; there was nothing to fix.

`waiting-on-person` means the last fix round could do nothing because every
thread it had left needs access the loop lacks. Name each from `blockedOnHuman`
and the access it needs: a person with that access closes it, or decides to
merge without it.

List `blockedOnHuman` separately and under its own heading, whatever the status.
Those are not a to-do list — they are questions someone is waiting on an answer
to, and the loop stopped because it had already said everything it could.

`no-progress` now has a second meaning worth spelling out: the only threads left
are ones a fix round already rejected and deliberately did not re-argue. Those are
usually a human's comments, which `/pr-address` replies to but never resolves.
Name them — the run ended because it had nothing left to say, not because the PR
is clean.

Report `conflicts` in every summary, in one line when there is nothing to say:

- `hadConflicts: false` — "no conflict with the base branch". Say it; silence
  reads as "nobody checked".
- `resolved: true` — name the files from `files` and say what `checks` ran. The
  rounds that followed reviewed this merge.
- `hadConflicts: true, resolved: false` — status is `conflicts-unresolved` and no
  round ran. Lead with that and quote the summary: the PR needs a person before
  the loop is worth running.
- `hadConflicts: null` — the forge was still computing after the retries, so the
  answer is unknown. Say that, not "no conflict".
- `conflicts: null` — the conflict agent failed, so nobody checked. The rounds ran
  anyway. Say so plainly rather than leaving it out.
