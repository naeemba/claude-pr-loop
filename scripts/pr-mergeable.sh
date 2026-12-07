#!/usr/bin/env bash
# Print whether a pull request merges cleanly into its base, as one word:
# MERGEABLE, CONFLICTING or UNKNOWN.
#
#   ~/.claude/scripts/pr-mergeable.sh <pr-number>
#   ~/.claude/scripts/pr-mergeable.sh <mr-iid> --forge gitlab
#
# The forge works mergeability out in the background after a push, and reads
# UNKNOWN (GitHub) or checking (GitLab) until it has. So an unsettled answer is
# read again, up to PR_MERGEABLE_TRIES times (6) PR_MERGEABLE_INTERVAL seconds
# apart (5). In practice it settles on the first retry. The bound is there
# because a merged pull request reads UNKNOWN forever; after it, UNKNOWN is
# printed and the caller decides. Exit 1, with nothing printed, when the forge
# cannot be read at all.
#
# GitHub: `mergeable` only. mergeStateStatus mixes in CI and draft state and
# reads UNSTABLE on a draft that merges cleanly.
# GitLab: MERGEABLE when has_conflicts is false and detailed_merge_status is
# settled. It need not be `mergeable`: a draft reads draft_status, a red
# pipeline ci_must_pass, and both still merge without conflicts. A reply with no
# detailed_merge_status (GitLab before 15.6) settles on merge_status instead;
# one with neither field is UNKNOWN.
set -uo pipefail
pr=${1:?usage: pr-mergeable.sh <pr-number> [--forge gitlab]}
forge=github
[ "${2:-}" = --forge ] && forge=${3:?usage: pr-mergeable.sh <pr-number> --forge gitlab}

if [ "$forge" = gitlab ]; then
  settings=$("$(dirname "$(readlink -f "$0")")/gitlab-remote.sh") || exit 1
  eval "$settings"
  read_once() {
    glab api "projects/$GITLAB_PROJECT/merge_requests/$pr" | jq -er '
      if .detailed_merge_status == null and .merge_status != null then
        (if (.merge_status | IN("unchecked", "checking", "cannot_be_merged_recheck")) then "UNKNOWN"
         elif .has_conflicts or .merge_status == "cannot_be_merged" then "CONFLICTING"
         else "MERGEABLE" end)
      elif (.detailed_merge_status | IN(null, "checking", "unchecked", "preparing")) then "UNKNOWN"
      elif .has_conflicts or .detailed_merge_status == "conflict" then "CONFLICTING"
      else "MERGEABLE" end'
  }
else
  read_once() { gh pr view "$pr" --json mergeable -q .mergeable; }
fi

tries=${PR_MERGEABLE_TRIES:-6} interval=${PR_MERGEABLE_INTERVAL:-5}
for ((try = 1; ; try++)); do
  mergeable=$(read_once) || exit 1
  [ "$mergeable" != UNKNOWN ] || [ "$try" -ge "$tries" ] && break
  sleep "$interval"
done
echo "$mergeable"
