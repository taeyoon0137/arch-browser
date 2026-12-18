#!/bin/bash
# Before a release button is pressed, checks from this machine everything that would otherwise fail in the
# Release notes or Release workflow and can be known beforehand (docs/updates.md, Release pipeline).
# It reads GitHub and the remote develop tip, and changes nothing. It ends by naming what only the run can show.
set -uo pipefail
cd "$(dirname "$0")/.."
REPO=taeyoon0137/arch-browser
failed=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; failed=1; }
has() { grep -qx "$2" <<< "$1"; }

git fetch --quiet --prune origin || { echo "FAIL  cannot fetch origin"; exit 1; }
develop=$(git rev-parse refs/remotes/origin/develop)
main=$(git rev-parse refs/remotes/origin/main)

# The scripts and notes as they are on the remote develop tip, whatever this checkout holds.
tree=$(mktemp -d)
trap 'rm -rf "$tree"' EXIT
git archive "$develop" scripts .changeset Packages/ARCH/Sources/Browsing/Resources | tar -x -C "$tree"

status=$(python3 -I -B "$tree/scripts/changeset.py" status 2>&1) || { bad "changesets on develop do not parse: $status"; status=""; }
pending=$(sed -n 's/.*; \([0-9]*\) pending changeset.*/\1/p' <<< "$status" | head -n 1)
secrets=$(gh api "repos/$REPO/actions/secrets" --paginate --jq '.secrets[].name') || bad "cannot list the repository secrets"

if [ "${pending:-0}" != 0 ]; then
  echo "Next step: Release notes ($pending changesets pending on develop ${develop:0:8})."
  next=$(sed -n 's/^next release: //p' <<< "$status")
  [ -n "$next" ] && ok "the next version is $next" || bad "changeset.py status names no next version"
  [ -n "$(gh api "repos/$REPO/actions/variables/OPENAI_MODEL" --jq .value 2> /dev/null)" ] \
    && ok "variable OPENAI_MODEL is set" || bad "set the repository variable OPENAI_MODEL"
  has "$secrets" OPENAI_API_KEY && ok "secret OPENAI_API_KEY exists" || bad "add the repository secret OPENAI_API_KEY"
  [ "$(gh api "repos/$REPO/actions/permissions/workflow" --jq .can_approve_pull_request_reviews)" = true ] \
    && ok "Actions may create pull requests" || bad "allow GitHub Actions to create pull requests (Settings > Actions > General)"
  branch="chore/release-notes-$(tr . - <<< "$next")"
  git ls-remote --exit-code --heads origin "$branch" > /dev/null \
    && bad "the branch $branch already exists; merge or close its pull request and delete it" || ok "the branch $branch is free"
  python3 -I -B "$tree/scripts/release_notes.py" prompt > /dev/null 2>&1 \
    && ok "the ranking prompt builds from the pending changesets" || bad "scripts/release_notes.py prompt fails on develop"
  echo "Only the run can show: the OpenAI key's quota (429) and whether the model's answer passes release_notes.py apply. Run it again if either fails; nothing is changed before the pull request opens."
else
  echo "Next step: Release (no changesets pending on develop ${develop:0:8})."
  version=$(sed -n 's/^version \(.*\); .*/\1/p' <<< "$status")
  grep -q "^### $version\$" "$tree/Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md" \
    && ok "the notes on develop are written for $version" || bad "WhatsNew.md on develop has no section for $version; run the Release notes step first"
  if [ "$develop" = "$main" ]; then bad "main is already at develop; there is nothing new to release"
  elif git merge-base --is-ancestor "$main" "$develop"; then ok "main fast-forwards to develop ($(git rev-list --count "$main..$develop") commits)"
  else bad "main is not behind develop; it cannot fast-forward"; fi
  for name in ARCH_CHROMIUM_TOKEN ARCH_DEVELOPER_ID_P12 ARCH_DEVELOPER_ID_P12_PASSWORD ARCH_PROVISIONING_PROFILE ARCH_NOTARY_KEY ARCH_NOTARY_KEY_ID ARCH_NOTARY_ISSUER ARCH_SPARKLE_PRIVATE_KEY; do
    has "$secrets" "$name" || bad "the repository secret $name is not set"
  done
  [ "$failed" = 0 ] && ok "the eight release secrets exist"
  protection=$(gh api "repos/$REPO/branches/main/protection" --jq '[.required_pull_request_reviews != null, .restrictions != null, .required_status_checks != null, (.lock_branch.enabled // false)] | any') \
    || protection=unknown
  [ "$protection" = false ] && ok "main's protection lets the workflow fast-forward it" || bad "main's protection would refuse the workflow's push (pull request, restriction, status check, or lock)"
  verify=$(gh api "repos/$REPO/commits/$develop/check-runs" --jq '[.check_runs[] | select(.name == "Pull Request Verify") | .conclusion] | join(",")')
  case "$verify" in
    *failure*) bad "the Check run of develop ${develop:0:8} failed" ;;
    "" | *null*) bad "the Check run of develop ${develop:0:8} has not finished" ;;
    *) ok "the Check run of develop ${develop:0:8} passed" ;;
  esac
  [ -z "$(gh run list -R "$REPO" --workflow release.yml --status in_progress --json databaseId --jq '.[].databaseId')" ] \
    && ok "no Release run is in progress" || bad "a Release run is in progress; wait for it"
  echo "Only the run can show: a macOS runner being available, the values of the signing, notary, and engine secrets (expiry), Apple's notarization, and the release build itself (swift build -c release, about 13 minutes)."
fi
exit "$failed"
