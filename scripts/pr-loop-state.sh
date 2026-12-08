#!/usr/bin/env bash
# Print what /pr-loop needs to know about a pull request before it starts, as
# four lines:
#
#   ~/.claude/scripts/pr-loop-state.sh <pr-number>
#
#   1. isDraft (true or false)
#   2. headRefName
#   3. the first line of the oldest `Review loop started` comment after the
#      latest `Review loop finished` one, or `none` when no loop was left open
#   4. `reviewed` when the account that posted that started comment has
#      submitted a review since, `unreviewed` when it has not, else `none`
#
# A started comment with no finished one after it is a loop killed partway.
# Only the loop's own account counts, on lines 3 and 4: a marker comment
# anyone else posts is ignored, so a commenter cannot make a later run skip
# its full review, and a teammate or a bot reviewing while the killed run was
# going does not mean the loop's round 1 posted.
set -uo pipefail
pr=${1:?usage: pr-loop-state.sh <pr-number>}
PR_LOOP_LOGIN=$(gh api user --jq .login) || exit 1
export PR_LOOP_LOGIN

gh pr view "$pr" --json isDraft,headRefName,comments,reviews --jq '
  [.comments[] | select(.author.login == $ENV.PR_LOOP_LOGIN
                        and (.body | test("^Review loop (started|finished)")))] as $markers
  | ($markers | map(.body | startswith("Review loop finished")) | rindex(true) // -1) as $finished
  | $markers[$finished + 1:] as $open
  | .isDraft,
    .headRefName,
    (if ($open | length) == 0 then "none" else ($open[0].body | split("\n")[0]) end),
    (if ($open | length) == 0 then "none"
     elif any(.reviews[]; .author.login == $open[0].author.login and .submittedAt > $open[0].createdAt) then "reviewed"
     else "unreviewed" end)'
