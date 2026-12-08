#!/usr/bin/env bash
# Self-check for pr-loop-state.sh. Stubs `gh` to run the script's jq over a
# fixed PR, so it runs with no network. Needs jq. Run it after touching the jq.
#   tests/pr-loop-state.test.sh
set -euo pipefail
cd "$(dirname "$0")"
script=$PWD/../scripts/pr-loop-state.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# gh stub: `gh api user` is the account `me`; otherwise applies the --jq
# program to $PR_JSON, as gh does.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "api user" ] && { echo me; exit 0; }
while [ $# -gt 0 ] && [ "$1" != --jq ]; do shift; done
jq -r "$2" <<<"$PR_JSON"
STUB
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

fail() { echo "FAIL: $*"; exit 1; }
comment() { printf '{"author":{"login":"%s"},"createdAt":"%s","body":"%s"}' "$1" "$2" "$3"; }
review() { printf '{"author":{"login":"%s"},"submittedAt":"%s"}' "$1" "$2"; }
# Runs the script over the given comments and reviews; sets $out to lines 3-4.
run() {
  PR_JSON="{\"isDraft\":true,\"headRefName\":\"topic\",\"comments\":[$1],\"reviews\":[$2]}"
  export PR_JSON
  local all; all=$("$script" 7)
  [ "$(sed -n 1,2p <<<"$all" | paste -sd/)" = "true/topic" ] || fail "first two lines: $all"
  out=$(sed -n 3,4p <<<"$all" | paste -sd/)
}

ready='Review loop started (PR was ready).\nFix commits land here'
draft='Review loop started (PR was a draft).\nFix commits land here'

run '' ''
[ "$out" = none/none ] || fail "no markers: $out"

run "$(comment me 2026-01-01T00:00:00Z "$ready"),$(comment me 2026-01-02T00:00:00Z 'Review loop finished: converged')" ''
[ "$out" = none/none ] || fail "finished last: $out"

# A single started comment and nothing else is an open loop.
run "$(comment me 2026-01-01T00:00:00Z "$ready")" ''
[ "$out" = "Review loop started (PR was ready)./unreviewed" ] || fail "one started: $out"

# Finished, then two started: the first started after it holds the PR's state.
run "$(comment me 2026-01-01T00:00:00Z "$ready"),$(comment me 2026-01-02T00:00:00Z 'Review loop finished: converged'),$(comment me 2026-01-03T00:00:00Z "$draft"),$(comment me 2026-01-04T00:00:00Z "$ready")" ''
[ "$out" = "Review loop started (PR was a draft)./unreviewed" ] || fail "two started: $out"

# A review before the started comment does not count; one after it does.
started=$(comment me 2026-01-03T00:00:00Z "$ready")
run "$started" "$(review me 2026-01-02T00:00:00Z)"
[ "${out#*/}" = unreviewed ] || fail "review before started: $out"
run "$started" "$(review me 2026-01-04T00:00:00Z)"
[ "${out#*/}" = reviewed ] || fail "review after started: $out"

# Someone else's review after it does not mean the loop reviewed.
run "$started" "$(review teammate 2026-01-04T00:00:00Z)"
[ "${out#*/}" = unreviewed ] || fail "other author's review: $out"

# A marker someone else posted does not open or close a loop.
run "$(comment teammate 2026-01-01T00:00:00Z "$ready")" ''
[ "$out" = none/none ] || fail "other author's started: $out"
run "$(comment me 2026-01-01T00:00:00Z "$ready"),$(comment teammate 2026-01-02T00:00:00Z 'Review loop finished: converged')" ''
[ "$out" = "Review loop started (PR was ready)./unreviewed" ] || fail "other author's finished: $out"

echo "pr-loop-state.sh: all checks passed"
