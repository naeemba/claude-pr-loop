#!/usr/bin/env bash
# Mark a draft PR ready for review, refusing one that conflicts with its base.
#
#   ~/.claude/scripts/pr-ready.sh <pr-number>
#
# A draft marked ready while it conflicts gets no CI, and the merge pushed after
# it then lands on a PR under review. So a conflict is refused while the PR is
# still a draft: merge the base in (the way /pr-conflicts does), push, and run
# this again. The last line is the outcome; exit 2 means it conflicts.
#
# mergeable is read with gh first, Dashboard or not: a shipped Dashboard's
# `pr ready` checks only isDraft, so it would mark a conflicting draft ready.
# Under Dashboard (DASHBOARD_COMMAND set) the ready call itself is `pr ready`,
# which rides out a GitHub 5xx; one that also refuses a conflict
# (`conflicts with <base>: <files>`) still exits 2. A Dashboard with no
# `pr ready` answers `unknown` or `no such command`; then, and without
# Dashboard, mark ready with `gh pr ready`.
set -uo pipefail
pr=${1:?usage: pr-ready.sh <pr-number>}

# Overridable so the self-check runs in seconds.
tries=${PR_READY_TRIES:-6} interval=${PR_READY_INTERVAL:-5}

# mergeable reads UNKNOWN while GitHub works it out: read it again before deciding.
for ((try = 1; ; try++)); do
  read -r mergeable base < <(gh pr view "$pr" --json mergeable,baseRefName \
    -q '"\(.mergeable) \(.baseRefName)"') || exit 1
  [ "$mergeable" != UNKNOWN ] && break
  [ "$try" -ge "$tries" ] && { echo "PR $pr: GitHub has not worked out whether it conflicts; run this again"; exit 1; }
  sleep "$interval"
done
if [ "$mergeable" = CONFLICTING ]; then
  echo "conflicts with $base — merge it in, then run this again"
  exit 2
fi
if [ -n "${DASHBOARD_COMMAND:-}" ]; then
  output=$(node "$DASHBOARD_COMMAND" pr ready "$pr" 2>&1)
  status=$?
  if ! grep -qiE '^(unknown|no such command)' <<<"$output"; then
    printf '%s\n' "$output"
    grep -q 'conflicts with' <<<"$output" && exit 2
    exit "$status"
  fi
fi
gh pr ready "$pr"
