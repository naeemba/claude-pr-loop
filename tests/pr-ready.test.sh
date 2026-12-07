#!/usr/bin/env bash
# Self-check for pr-ready.sh. Stubs `node` (Dashboard) and `gh`, so it runs
# with no network and no Dashboard.
#   tests/pr-ready.test.sh
set -euo pipefail
cd "$(dirname "$0")"
script=$PWD/../scripts/pr-ready.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# Dashboard stub: prints $DASHBOARD_REPLY and exits $DASHBOARD_EXIT.
cat > "$work/bin/node" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$WORK/node-calls"
printf '%s\n' "$DASHBOARD_REPLY"
exit "${DASHBOARD_EXIT:-0}"
STUB
# gh stub: mergeable $GH_MERGEABLE (UNKNOWN for the first $GH_UNSETTLED reads),
# base main; `pr ready` prints what gh does.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$WORK/gh-calls"
case "$1 $2" in
  "pr view")
    case "$*" in *baseRefName*) echo main; exit ;; esac
    mergeable=${GH_MERGEABLE:-MERGEABLE}
    [ "$(grep -c 'json mergeable' "$WORK/gh-calls")" -le "${GH_UNSETTLED:-0}" ] && mergeable=UNKNOWN
    echo "$mergeable" ;;
  "pr ready") echo "✓ Pull request #$3 is marked as \"ready for review\"" ;;
esac
STUB
chmod +x "$work/bin/node" "$work/bin/gh"
export PATH="$work/bin:$PATH" WORK=$work PR_MERGEABLE_INTERVAL=0

fail() { echo "FAIL: $*"; exit 1; }
# Sets $out to the last line and $code to the exit status.
run() { : > "$work/gh-calls"; : > "$work/node-calls"; code=0; out=$("$script" 7 2>&1 | tail -1; exit "${PIPESTATUS[0]}") || code=$?; }
calls() { grep -c "^$1" "$work/gh-calls" || true; }

# Dashboard with pr ready: mergeable is read with gh, then Dashboard's answer
# is the outcome and gh never marks it ready.
DASHBOARD_COMMAND=/x DASHBOARD_REPLY='marked ready' run
[ "$code/$out" = "0/marked ready" ] || fail "dashboard ready: $code/$out"
[ "$(calls 'pr ready')" = 0 ] || fail "dashboard ready also called gh pr ready"

# A conflicting draft is refused before Dashboard, whose shipped pr ready only
# checks isDraft and would mark it ready.
DASHBOARD_COMMAND=/x DASHBOARD_REPLY='marked ready' GH_MERGEABLE=CONFLICTING run
[ "$code" = 2 ] || fail "dashboard with conflict: $code/$out"
[ -s "$work/node-calls" ] && fail "conflicting PR reached Dashboard"

# Its conflict refusal exits 2, so the caller merges the base while it is a draft.
DASHBOARD_COMMAND=/x DASHBOARD_REPLY='conflicts with main: a.ts' DASHBOARD_EXIT=1 run
[ "$code/$out" = "2/conflicts with main: a.ts" ] || fail "dashboard conflict: $code/$out"

# Any other refusal keeps its own exit code.
DASHBOARD_COMMAND=/x DASHBOARD_REPLY='no pull request 7' DASHBOARD_EXIT=1 run
[ "$code/$out" = "1/no pull request 7" ] || fail "dashboard failure: $code/$out"

# A Dashboard with no pr ready falls back to gh, mergeable checked first.
for reply in 'unknown pr verb: ready' 'no such command: ready'; do
  DASHBOARD_COMMAND=/x DASHBOARD_REPLY=$reply DASHBOARD_EXIT=1 run
  [ "$code" = 0 ] && [ "$(calls 'pr ready')" = 1 ] || fail "old dashboard ($reply): $code/$out"
done

# Without Dashboard: a clean PR is marked ready with gh.
DASHBOARD_COMMAND= run
[ "$code" = 0 ] && [ "$(calls 'pr ready')" = 1 ] || fail "gh ready: $code/$out"

# A conflicting one is refused while still a draft, never marked.
DASHBOARD_COMMAND= GH_MERGEABLE=CONFLICTING run
[ "$code/$out" = "2/conflicts with main — merge it in, then run this again" ] || fail "gh conflict: $code/$out"
[ "$(calls 'pr ready')" = 0 ] || fail "conflicting PR marked ready"

# UNKNOWN is read again before deciding, never taken as clean.
DASHBOARD_COMMAND= GH_UNSETTLED=2 GH_MERGEABLE=CONFLICTING run
[ "$code" = 2 ] || fail "unknown then conflict: $code/$out"
DASHBOARD_COMMAND= GH_UNSETTLED=99 PR_MERGEABLE_TRIES=2 run
[ "$code" = 1 ] && [ "$(calls 'pr ready')" = 0 ] || fail "never settled: $code/$out"

# Called through a link, it still finds pr-mergeable.sh beside the real file.
mkdir "$work/linked" && ln -s "$script" "$work/linked/pr-ready.sh"
script=$work/linked/pr-ready.sh DASHBOARD_COMMAND= run
[ "$code" = 0 ] || fail "pr-ready.sh through a link: $code/$out"

echo "pr-ready.sh: all checks passed"
