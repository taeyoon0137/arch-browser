#!/bin/bash
# Check one PR or the ordered part of a stack through the selected PR. With --merge, squash merge the checked PR.
# Every failure names its cause and what to do next.
set -uo pipefail
cd "$(dirname "$0")/.."
export GITHUB_REPOSITORY=taeyoon0137/arch-browser
usage="Usage: ./scripts/check_pr.sh NUMBER [--merge], with the pull request's number and its head checked out."
fail() { echo "check_pr: $1" >&2; exit "${2:-1}"; }
number=${1:-}
[[ "$number" =~ ^[0-9]+$ ]] || fail "'${number}' is not a pull request number. $usage" 2
merge=${2:-}
[[ -z "$merge" || "$merge" == --merge ]] || fail "'$merge' is not an option; only --merge is. $usage" 2
git fetch --prune origin || fail "Could not fetch origin (see Git's message above). Check the network and your GitHub access (gh auth status), then retry."
base=$(git rev-parse refs/remotes/origin/develop) || fail "This clone has no origin/develop. Check that origin is $GITHUB_REPOSITORY, fetch and retry."
revision=$(git rev-parse HEAD) || fail "HEAD does not name a commit. Check out the head of PR #$number and retry."
# The merge review of each pull request that would merge (scripts/review.py), before the slower checks; git_guard.py
# requires it again for the revision they ran on.
python3 -B scripts/review.py merge "$number" \
  || fail "The merge review of PR #$number is incomplete or could not be read (see above). Fill the rows in the files it names and run this again."
./scripts/verify.sh --since "$base" \
  || fail "The local checks failed at ${revision:0:8} (see above). Fix them, commit, push, and run this again."
# The pull request and develop must still be what was just checked.
git fetch --prune origin || fail "Could not fetch origin after the checks (see Git's message above). Retry once the network is back."
python3 -B scripts/git_guard.py pr "$number" "$base" "$revision" || exit 1
echo "$revision"
[[ -n "$merge" ]] || exit 0
# Pass the PR's own title and body: GitHub's default squash message adds a co-author line for each other commit author.
message=$(mktemp) || fail "Could not create a temporary file for the merge message. Check the disk space and \$TMPDIR, then retry."
trap 'rm -f "$message"' EXIT
gh pr view "$number" -R "$GITHUB_REPOSITORY" --json body --jq .body > "$message" \
  || fail "Could not read PR #$number's body (see gh's message above). Check gh auth status and retry; nothing was merged."
title=$(gh pr view "$number" -R "$GITHUB_REPOSITORY" --json title --jq .title) \
  || fail "Could not read PR #$number's title (see gh's message above). Check gh auth status and retry; nothing was merged."
gh pr merge "$number" -R "$GITHUB_REPOSITORY" --squash --match-head-commit "$revision" \
  --subject "$title (#$number)" --body-file "$message" \
  || fail "GitHub did not merge PR #$number at ${revision:0:8} (see gh's message above). If its head moved, check out the new head and run this again; if required checks are pending or failed, wait for them or fix them first."
