#!/usr/bin/env bash
# Self-check for pr-wait-checks.sh. Stubs `node` (Dashboard) and `gh`, so it
# runs with no network and no Dashboard.
#   tests/pr-wait-checks.test.sh
set -euo pipefail
cd "$(dirname "$0")"
script=$PWD/../scripts/pr-wait-checks.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# Dashboard stub: prints $DASHBOARD_REPLY and exits $DASHBOARD_EXIT.
cat > "$work/bin/node" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$DASHBOARD_REPLY"
exit "${DASHBOARD_EXIT:-0}"
STUB
# gh stub: head sha abc123 (old999 for the first $GH_STALE views), mergeable
# $GH_MERGEABLE (UNKNOWN for the first $GH_UNSETTLED views), runs from $GH_RUNS
# once $GH_EMPTY lists have come back empty, plus $GH_LATE from $GH_LATE_GAP
# lists after that (default 1); a run fails if named in $GH_FAIL, and ends with
# every job skipped if named in $GH_SKIPPED, and neutral if named in
# $GH_NEUTRAL. Runs are
# created now, except $GH_OLD, listed every time as created an hour ago; the
# script's own -q filter picks among them.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$WORK/gh-calls"
count() { grep -c "^$1" "$WORK/gh-calls"; }
stamp() { date -u -d "@$1" +%FT%TZ 2>/dev/null || date -u -r "$1" +%FT%TZ; }
case "$1 $2" in
  "pr view")
    view_count=$(count 'pr view')
    sha=abc123 mergeable=${GH_MERGEABLE:-MERGEABLE}
    [ "$view_count" -le "${GH_STALE:-0}" ] && sha=old999
    [ "$view_count" -le "${GH_UNSETTLED:-0}" ] && mergeable=UNKNOWN
    echo "$sha $mergeable main" ;;
  "workflow list") printf "%s" "${GH_WORKFLOWS-2}" ;;
  "run list")
    list_count=$(count 'run list') empty=${GH_EMPTY:-0} ids=
    [ "$list_count" -gt "$empty" ] && ids=$GH_RUNS
    [ "$list_count" -gt $((empty + ${GH_LATE_GAP:-1})) ] && ids+=" ${GH_LATE:-}"
    now=$(stamp "$(date +%s)") old=$(stamp $(($(date +%s) - 3600)))
    for id in $ids; do echo "{\"databaseId\":$id,\"createdAt\":\"$now\"}"; done |
      cat - <(for id in ${GH_OLD:-}; do echo "{\"databaseId\":$id,\"createdAt\":\"$old\"}"; done) |
      jq -rs "${@: -1}" ;;
  "run view")
    conclusion=success
    [ "$3" = "${GH_SKIPPED:-}" ] && conclusion=skipped
    [ "$3" = "${GH_NEUTRAL:-}" ] && conclusion=neutral
    [ "$3" = "${GH_FAIL:-}" ] && conclusion=failure
    echo "$conclusion" ;;
esac
STUB
chmod +x "$work/bin/node" "$work/bin/gh"
export PATH="$work/bin:$PATH" WORK=$work GH_RUNS="11 12" PR_WAIT_INTERVAL=0

fail() { echo "FAIL: $*"; exit 1; }
run() { rm -f "$work/gh-calls"; "$script" 7 "$@" 2>&1 | tail -1; }
calls() { grep -c "^$1" "$work/gh-calls"; }

# Dashboard with pr wait: its last line is the answer, gh is never touched.
out=$(DASHBOARD_COMMAND=/x DASHBOARD_REPLY=$'waiting\nchecks passed on abc123' run)
[ "$out" = "checks passed on abc123" ] || fail "dashboard pass: $out"
[ ! -e "$work/gh-calls" ] || fail "gh called under dashboard"
out=$(DASHBOARD_COMMAND=/x DASHBOARD_REPLY='conflicts with main: a.ts — merge main' DASHBOARD_EXIT=1 run) || true
[ "$out" = "conflicts with main: a.ts — merge main" ] || fail "dashboard conflict: $out"

# Dashboard without pr wait (unknown, or 2.54's "no such command") falls back to gh.
for reply in 'unknown command: pr wait' 'no such command: wait'; do
  out=$(DASHBOARD_COMMAND=/x DASHBOARD_REPLY=$reply run)
  [ "$out" = "checks passed on abc123" ] || fail "fallback on '$reply': $out"
  grep -q -- '--commit abc123' "$work/gh-calls" || fail "did not list the head sha's runs"
done

# No Dashboard: gh watches every run of the head sha, and reports the failing one.
out=$(DASHBOARD_COMMAND= run)
[ "$out" = "checks passed on abc123" ] || fail "gh pass: $out"
[ "$(grep -c 'run watch' "$work/gh-calls")" = 2 ] || fail "did not watch both runs"
if out=$(DASHBOARD_COMMAND= GH_FAIL=12 run); then fail "failed run exited 0"; fi
[ "$out" = "checks failed on abc123: run 12" ] || fail "gh failure: $out"

# Conflicts and a repo with no workflows answer at once, without listing runs.
out=$(DASHBOARD_COMMAND= GH_MERGEABLE=CONFLICTING run) || true
[ "$out" = "conflicts with main — merge it in before CI can run" ] || fail "gh conflict: $out"
out=$(DASHBOARD_COMMAND= GH_WORKFLOWS= run)
[ "$out" = "no CI run for abc123: the repo has no workflows" ] || fail "no workflows: $out"
! grep -q 'run list' "$work/gh-calls" || fail "listed runs with no workflows"

# No run yet: list again until one shows up; none in time is "no CI run".
out=$(DASHBOARD_COMMAND= GH_EMPTY=2 run)
[ "$out" = "checks passed on abc123" ] || fail "poll: $out"
[ "$(calls 'run watch')" = 2 ] || fail "poll did not watch both runs"
out=$(DASHBOARD_COMMAND= GH_EMPTY=99 PR_WAIT_TRIES=3 run)
[ "$out" = "no CI run for abc123" ] || fail "timeout: $out"
[ "$(calls 'run list')" = 3 ] || fail "timeout listed $(calls 'run list') times, not 3"

# A run that starts after the first ones finish is watched too, and its
# failure is reported.
if out=$(DASHBOARD_COMMAND= GH_LATE=13 GH_FAIL=13 run); then fail "late failed run exited 0"; fi
[ "$out" = "checks failed on abc123: run 13" ] || fail "late run: $out"
# A late run is still watched when the first run itself took a few lists to
# show up: the quiet window counts only lists after the last new run.
if out=$(DASHBOARD_COMMAND= GH_EMPTY=2 GH_LATE=13 GH_LATE_GAP=2 GH_FAIL=13 run); then
  fail "late run after a slow first run exited 0"
fi
[ "$out" = "checks failed on abc123: run 13" ] || fail "late run after slow first: $out"

# A run created before the wait started (a draft push's) is never watched, and
# is not enough on its own.
out=$(DASHBOARD_COMMAND= GH_OLD=10 run)
[ "$out" = "checks passed on abc123" ] || fail "old run present: $out"
! grep -q 'run watch 10' "$work/gh-calls" || fail "watched a run from before the wait"
out=$(DASHBOARD_COMMAND= GH_RUNS= GH_OLD=10 PR_WAIT_TRIES=3 run)
[ "$out" = "no CI run for abc123" ] || fail "only an old run: $out"

# A run whose every job was skipped is no run yet: alone it is "no CI run", and
# a real run beside it or after it is still waited for.
out=$(DASHBOARD_COMMAND= GH_RUNS=11 GH_SKIPPED=11 PR_WAIT_TRIES=3 run)
[ "$out" = "no CI run for abc123" ] || fail "skipped-only run: $out"
if out=$(DASHBOARD_COMMAND= GH_SKIPPED=11 GH_FAIL=12 run); then fail "skipped beside a failed run exited 0"; fi
[ "$out" = "checks failed on abc123: run 12" ] || fail "skipped beside failed: $out"
out=$(DASHBOARD_COMMAND= GH_RUNS=11 GH_SKIPPED=11 GH_LATE=13 GH_LATE_GAP=4 PR_WAIT_TRIES=6 run)
[ "$out" = "checks passed on abc123" ] || fail "skipped then real run: $out"
grep -q 'run watch 13' "$work/gh-calls" || fail "did not wait past the skipped run"
# A neutral run counts as a pass, not a failure.
out=$(DASHBOARD_COMMAND= GH_NEUTRAL=12 run)
[ "$out" = "checks passed on abc123" ] || fail "neutral run: $out"

# A stale head is waited out when the pushed sha is passed, and reported if it
# never moves; an UNKNOWN mergeable is read again before deciding.
out=$(DASHBOARD_COMMAND= GH_STALE=2 run abc123)
[ "$out" = "checks passed on abc123" ] || fail "stale head: $out"
! grep -q 'old999' "$work/gh-calls" || fail "listed the stale sha's runs"
out=$(DASHBOARD_COMMAND= GH_STALE=99 PR_WAIT_TRIES=2 run abc123) || true
[ "$out" = "PR 7 never showed abc123 (head is old999)" ] || fail "head never moved: $out"
# Under Dashboard the passed sha is waited for before pr wait reads the head.
out=$(DASHBOARD_COMMAND=/x DASHBOARD_REPLY='checks passed on abc123' GH_STALE=2 run abc123)
[ "$out" = "checks passed on abc123" ] || fail "dashboard stale head: $out"
[ "$(calls 'pr view')" = 3 ] || fail "dashboard ran before the head moved"
out=$(DASHBOARD_COMMAND=/x DASHBOARD_REPLY='checks passed on old999' GH_STALE=99 PR_WAIT_TRIES=2 run abc123) || true
[ "$out" = "PR 7 never showed abc123 (head is old999)" ] || fail "dashboard head never moved: $out"
out=$(DASHBOARD_COMMAND= GH_UNSETTLED=2 GH_MERGEABLE=CONFLICTING run) || true
[ "$out" = "conflicts with main — merge it in before CI can run" ] || fail "unknown mergeable: $out"
[ "$(calls 'pr view')" = 3 ] || fail "mergeable read $(calls 'pr view') times, not 3"

echo "pr-wait-checks: all checks passed"
