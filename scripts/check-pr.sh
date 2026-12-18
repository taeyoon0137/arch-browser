#!/bin/bash
# Check one PR or the ordered part of a stack through the selected PR. With --merge, squash merge the checked PR.
set -euo pipefail
cd "$(dirname "$0")/.."
export GITHUB_REPOSITORY=taeyoon0137/arch-browser
number=${1:?Pass the pull request number}
[[ "$number" =~ ^[0-9]+$ ]] || exit 2
merge=${2:-}
[[ -z "$merge" || "$merge" == --merge ]] || exit 2
git fetch --prune origin
base=$(git rev-parse refs/remotes/origin/develop)
revision=$(git rev-parse HEAD)
./scripts/verify.sh --since "$base"
# The pull request and develop must still be what was just checked.
git fetch --prune origin
python3 -B scripts/policy.py pr "$number" "$base" "$revision"
echo "$revision"
[[ -n "$merge" ]] || exit 0
# Pass the PR's own title and body: GitHub's default squash message adds a co-author line for each other commit author.
message=$(mktemp)
trap 'rm -f "$message"' EXIT
gh pr view "$number" -R "$GITHUB_REPOSITORY" --json body --jq .body > "$message"
title=$(gh pr view "$number" -R "$GITHUB_REPOSITORY" --json title --jq .title)
gh pr merge "$number" -R "$GITHUB_REPOSITORY" --squash --match-head-commit "$revision" \
  --subject "$title (#$number)" --body-file "$message"
