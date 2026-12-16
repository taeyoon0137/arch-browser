#!/bin/bash
# Check one PR or the ordered part of a stack through the selected PR.
set -euo pipefail
cd "$(dirname "$0")/.."
export GITHUB_REPOSITORY=taeyoon0137/arch-browser
number=${1:?Pass the pull request number}
[[ "$number" =~ ^[0-9]+$ ]] || exit 2
git fetch --prune origin
base=$(git rev-parse refs/remotes/origin/develop)
revision=$(git rev-parse HEAD)
snapshot() {
  python3 -B scripts/policy.py pr "$number" "$base" "$revision"
}
before=$(snapshot)
git diff --check "$base...$revision"
./scripts/verify.sh --since "$base"
# Every PR in the checked range needs a passing Verify job from the Check workflow.
while read -r pr digest; do
  gh pr checks "$pr" -R "$GITHUB_REPOSITORY" --watch --fail-fast
  gh pr checks "$pr" -R "$GITHUB_REPOSITORY" --json name,state \
    --jq '.[] | select(.name == "Verify" and .state == "SUCCESS") | .name' | grep -qx Verify
done <<< "$before"
git fetch --prune origin
after=$(snapshot)
if [[ "$after" != "$before" ]]; then
  echo "The reviewed stack or decision changed during verification." >&2
  exit 1
fi
echo "$revision"
