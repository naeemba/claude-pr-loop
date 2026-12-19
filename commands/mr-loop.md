---
description: Run the full GitLab MR review -> fix -> re-review chain with fresh-context subagents (up to 6 rounds). Subagents push commits autonomously.
argument-hint: <mr-iid>
---

Run the review/fix/re-review loop for merge request !$ARGUMENTS on GitLab.

The argument must be the merge request's iid alone; the project comes from the
remote. If it holds anything else (`644 284`), stop and say so: two bare numbers
do not say which one is the iid.

Before anything else, check the installed workflow copy is current. It is a
copy, not a link, so a `git pull` in the checkout leaves it running old code
next to new command files:

    checkout=$(dirname "$(dirname "$(readlink ~/.claude/commands/pr-loop.md)")") && cmp -s "$checkout/workflows/pr-loop.js" ~/.claude/workflows/pr-loop.js

If it fails, stop and tell the user to re-run `./install.sh` in the checkout.

Call the `Workflow` tool with:
- `scriptPath`: the ABSOLUTE path to `pr-loop.js` — your home directory followed
  by `/.claude/workflows/pr-loop.js`. The Workflow tool does not expand `~`.
- `args`: `{ "pr": "$ARGUMENTS", "forge": "gitlab", "mergeable": "<word>" }`,
  where the word is what `~/.claude/scripts/pr-mergeable.sh $ARGUMENTS --forge
  gitlab` prints (MERGEABLE, CONFLICTING or UNKNOWN). Run it in the same Bash
  call as the auth check below, after it; the workflow cannot run commands, and
  MERGEABLE spares it the conflict agent. If the script fails, pass no word.
  Plus any of `stopAt`, `maxRounds`, `startAt`, `worktree`, `model`,
  `reviewModel`, `fixModel`, `conflictsModel`, `reviewSkills` and `extraRules`, which mean
  exactly what they mean for `/pr-loop`; see that file for each, and for the
  rule against patching `pr-loop.js` for one run. **`forge` is not optional here**: leave it out and
  every round runs the GitHub commands and `gh` against a project that has no
  pull requests.

This is explicit user opt-in for multi-agent orchestration — they invoked this slash command.

It is the same workflow `/pr-loop` runs; `forge: "gitlab"` only swaps which
command file each round executes — `/mr-review`, `/mr-rereview`, `/mr-address`
instead of their `pr-` twins — which script lists the open threads, and how the
conflict step asks about conflicts (`pr-mergeable.sh --forge gitlab`, which
reads `has_conflicts`, `merge_status` and `detailed_merge_status` on the MR, not
`gh pr view`).
Rounds, counts, the severity floor and every stopping rule are identical.

Read `~/.claude/commands/pr-loop.md` for the rest: the review dimensions, the
severity floor, the conflict step that runs before the loop, the final check
after the last fix round, and what each final status means. All of it applies
unchanged. On GitLab the final check's revert pushes the way `/mr-address` does
and reopens a thread with `PUT .../discussions/<id> resolved=false`.
Two words differ — pull request is merge request, and the number is the MR's
project-scoped **iid**, the `!123` a human sees.

## Before starting

`glab` must be installed and authenticated against the GitLab host, and that
host must be reachable — some of these live on a LAN and need the VPN up. Check
once, here, rather than letting six subagents each rediscover it:

    eval "$(~/.claude/scripts/gitlab-remote.sh)" && glab auth status --hostname "$GITLAB_HOST"

`--hostname` is what makes this a check. Bare `glab auth status` reports on every
host `glab` knows, so being logged in to `gitlab.com` — nearly everyone is —
prints green while `git.example.lan` sits behind a VPN that is down, which is the one
case this paragraph exists to catch. It also catches never having authenticated
against the self-hosted host at all. The `eval` has to be in the same call: a
Bash tool call is a fresh shell, and `glab` reads the host out of `GITLAB_HOST`.

If it fails, stop and say so. A loop whose every round cannot reach the forge
burns twelve agents to report the same connection error.

> NOTE: the per-round subagent prompts live in `~/.claude/workflows/pr-loop.js`
> and execute the `/mr-conflicts` (first, before any round), `/mr-review`,
> `/mr-rereview` and `/mr-address` command bodies verbatim, which in turn execute their `pr-` twins with the forge translated.
> Keep the script and these command files in sync when either changes.
