#!/usr/bin/env bash
# Self-check for pr-mergeable.sh. Stubs `gh` and `glab`, so it runs with no
# network. The GitLab cases run in a scratch repo whose remote is on GitLab.
#   tests/pr-mergeable.test.sh
set -euo pipefail
script=$(cd "$(dirname "$0")/../scripts" && pwd)/pr-mergeable.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo"
git -C "$work/repo" init -q
git -C "$work/repo" remote add origin git@gitlab.example.com:group/project.git
cd "$work/repo"

# Both stubs answer UNKNOWN (gh) or `checking` (glab) for the first
# $UNSETTLED reads, then $GH_MERGEABLE or the merge request $GLAB_REPLY.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$WORK/calls"
[ "$(wc -l < "$WORK/calls")" -le "${UNSETTLED:-0}" ] && { echo UNKNOWN; exit; }
echo "$GH_MERGEABLE"
STUB
cat > "$work/bin/glab" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$WORK/calls"
[ "$(wc -l < "$WORK/calls")" -le "${UNSETTLED:-0}" ] && { echo '{"has_conflicts":false,"detailed_merge_status":"checking"}'; exit; }
echo "$GLAB_REPLY"
STUB
chmod +x "$work/bin/gh" "$work/bin/glab"
export PATH="$work/bin:$PATH" WORK=$work PR_MERGEABLE_INTERVAL=0

fail() { echo "FAIL: $*"; exit 1; }
# Sets $out to the output, $code to the exit status, $reads to the forge calls.
run() { : > "$work/calls"; code=0; out=$("$script" "$@" 2>/dev/null) || code=$?; reads=$(wc -l < "$work/calls"); }

# GitHub's word is printed as it is.
for word in MERGEABLE CONFLICTING; do
  GH_MERGEABLE=$word run 7
  [ "$code/$out/$reads" = "0/$word/1" ] || fail "github $word: $code/$out/$reads"
done
grep -q 'pr view 7 --json mergeable' "$work/calls" || fail "github read: $(cat "$work/calls")"

# UNKNOWN is read again until it settles, and printed once the tries run out.
GH_MERGEABLE=CONFLICTING UNSETTLED=2 run 7
[ "$code/$out/$reads" = "0/CONFLICTING/3" ] || fail "github settles: $code/$out/$reads"
GH_MERGEABLE=MERGEABLE UNSETTLED=99 PR_MERGEABLE_TRIES=3 run 7
[ "$code/$out/$reads" = "0/UNKNOWN/3" ] || fail "github never settles: $code/$out/$reads"

# A project id beside the iid would skip --forge and ask GitHub about !644.
GH_MERGEABLE=MERGEABLE run 644 12 --forge gitlab
[ "$code/$out/$reads" = "2//0" ] || fail "project id beside the iid: $code/$out/$reads"

# A forge that cannot be read prints nothing and exits 1.
printf '#!/usr/bin/env bash\nexit 1\n' > "$work/bin/gh"
run 7
[ "$code/$out" = "1/" ] || fail "github unreachable: $code/$out"

# GitLab: has_conflicts decides once detailed_merge_status has settled. A
# draft reads draft_status and still merges cleanly.
gitlab() { GLAB_REPLY="{\"has_conflicts\":$1,\"detailed_merge_status\":\"$2\"}" run 12 --forge gitlab; }
gitlab false mergeable;    [ "$out" = MERGEABLE ] || fail "gitlab mergeable: $code/$out"
gitlab false draft_status; [ "$out" = MERGEABLE ] || fail "gitlab draft: $code/$out"
gitlab true conflict;      [ "$out" = CONFLICTING ] || fail "gitlab conflict: $code/$out"
gitlab false conflict;     [ "$out" = CONFLICTING ] || fail "gitlab conflict status: $code/$out"
grep -q 'projects/group%2Fproject/merge_requests/12' "$work/calls" || fail "gitlab read: $(cat "$work/calls")"

for status in checking unchecked preparing; do
  PR_MERGEABLE_TRIES=2 gitlab false "$status"
  [ "$code/$out/$reads" = "0/UNKNOWN/2" ] || fail "gitlab $status: $code/$out/$reads"
done
UNSETTLED=1 gitlab true conflict
[ "$code/$out/$reads" = "0/CONFLICTING/2" ] || fail "gitlab settles: $code/$out/$reads"

# The rest send a whole reply. A draft whose target just moved: in recheck,
# has_conflicts reads false (seen on a real, non-draft merge request) and
# draft_status hides the conflict, so merge_status decides.
reply() { GLAB_REPLY=$1 run 12 --forge gitlab; }
PR_MERGEABLE_TRIES=2 reply '{"has_conflicts":false,"merge_status":"cannot_be_merged_recheck","detailed_merge_status":"draft_status"}'
[ "$code/$out/$reads" = "0/UNKNOWN/2" ] || fail "gitlab draft in recheck: $code/$out/$reads"
reply '{"has_conflicts":false,"merge_status":"cannot_be_merged","detailed_merge_status":"draft_status"}'
[ "$out" = CONFLICTING ] || fail "gitlab conflicting draft: $code/$out"
reply '{"has_conflicts":false,"merge_status":"can_be_merged","detailed_merge_status":"draft_status"}'
[ "$out" = MERGEABLE ] || fail "gitlab clean draft: $code/$out"

# A reply with no detailed_merge_status (GitLab before 15.6) settles on
# merge_status; with neither field it is UNKNOWN.
PR_MERGEABLE_TRIES=2 reply '{"has_conflicts":false,"merge_status":"checking"}'
[ "$code/$out/$reads" = "0/UNKNOWN/2" ] || fail "gitlab no detailed status: $code/$out/$reads"
reply '{"has_conflicts":false,"merge_status":"cannot_be_merged"}'
[ "$out" = CONFLICTING ] || fail "gitlab cannot_be_merged: $code/$out"
reply '{"has_conflicts":false,"merge_status":"can_be_merged"}'
[ "$out" = MERGEABLE ] || fail "gitlab can_be_merged: $code/$out"
PR_MERGEABLE_TRIES=2 reply '{"has_conflicts":false}'
[ "$code/$out/$reads" = "0/UNKNOWN/2" ] || fail "gitlab no status at all: $code/$out/$reads"

# Called through a link, it still finds gitlab-remote.sh beside the real file.
mkdir "$work/linked" && ln -s "$script" "$work/linked/pr-mergeable.sh"
script=$work/linked/pr-mergeable.sh GLAB_REPLY='{"has_conflicts":false,"detailed_merge_status":"mergeable"}' run 12 --forge gitlab
[ "$out" = MERGEABLE ] || fail "through a link: $code/$out"

# glab failing with a JSON error body prints nothing and exits 1.
printf '#!/usr/bin/env bash\necho %s\nexit 1\n' "'{\"message\":\"404 Not found\"}'" > "$work/bin/glab"
run 12 --forge gitlab
[ "$code/$out" = "1/" ] || fail "gitlab unreachable: $code/$out"

echo "pr-mergeable.sh: all checks passed"
