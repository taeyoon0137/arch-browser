#!/bin/bash
# Before a release button is pressed, checks from this machine everything that would otherwise fail in the
# Release notes or Release workflow and can be known beforehand (docs/updates.md, Release pipeline).
# It reads GitHub and the remote develop tip, and changes nothing but the private review record that
# scripts/review.py keeps outside the checkout. It ends by naming what only the run can show.
# Each FAIL line names the cause and what to do next.
set -uo pipefail
cd "$(dirname "$0")/.."
REPO=taeyoon0137/arch-browser
failed=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; failed=1; }
has() { grep -qx "$2" <<< "$1"; }
first() { head -n 1 <<< "$1"; }
# Requires the review of everything since the last release (scripts/review.py), from this checkout's script.
reviewed() {
  if python3 -B scripts/review.py "$1"; then ok "the $1 review covers every commit and changeset since the last release"
  else bad "the $1 review is incomplete or could not be read (see above); fill the rows in the file it names, then rerun"; fi
}
# Runs gh, keeping its answer in $out and its first error line in $err.
ask() { local status; out=$(gh "$@" 2> "$errfile"); status=$?; err=$(head -n 1 "$errfile"); return "$status"; }

errfile=$(mktemp) || { echo "FAIL  cannot create a temporary file; check the disk space and \$TMPDIR"; exit 1; }
tree=$(mktemp -d) || { echo "FAIL  cannot create a temporary folder; check the disk space and \$TMPDIR"; exit 1; }
trap 'rm -rf "$tree" "$errfile"' EXIT

git fetch --quiet --prune origin || { echo "FAIL  cannot fetch origin (see Git's message above); check the network and gh auth status, then rerun"; exit 1; }
develop=$(git rev-parse refs/remotes/origin/develop) || { echo "FAIL  this clone has no origin/develop; check that origin is $REPO, then rerun"; exit 1; }
main=$(git rev-parse refs/remotes/origin/main) || { echo "FAIL  this clone has no origin/main; check that origin is $REPO, then rerun"; exit 1; }

# The scripts and notes as they are on the remote develop tip, whatever this checkout holds.
git archive "$develop" scripts .changeset Packages/ARCH/Sources/Browsing/Resources | tar -x -C "$tree" \
  || { echo "FAIL  cannot unpack scripts and changesets from develop ${develop:0:8} (see above); check that those paths exist there, then rerun"; exit 1; }

status=$(python3 -I -B "$tree/scripts/changeset.py" status 2>&1) \
  || { bad "changeset.py status fails on develop ${develop:0:8}: $(first "$status"); fix the changeset it names in a PR to develop"; status=""; }
pending=$(sed -n 's/.*; \([0-9]*\) pending changeset.*/\1/p' <<< "$status" | head -n 1)
if ask api "repos/$REPO/actions/secrets" --paginate --jq '.secrets[].name'; then secrets=$out; secrets_known=1
else secrets=""; secrets_known=0; bad "cannot list the repository secrets: $err; check that gh is signed in with admin access to $REPO"; fi

if [ "${pending:-0}" != 0 ]; then
  echo "Next step: Release notes ($pending changesets pending on develop ${develop:0:8})."
  next=$(sed -n 's/^next release: //p' <<< "$status")
  [ -n "$next" ] && ok "the next version is $next" \
    || bad "changeset.py status names no next version; run it on develop to see why and fix the changesets"
  if ask api "repos/$REPO/actions/variables/OPENAI_MODEL" --jq .value; then
    [ -n "$out" ] && ok "variable OPENAI_MODEL is set" || bad "the repository variable OPENAI_MODEL is empty; set it to a model name"
  elif [[ "$err" == *"HTTP 404"* ]]; then bad "the repository variable OPENAI_MODEL is not set; add it (Settings > Secrets and variables > Actions > Variables)"
  else bad "cannot read the variable OPENAI_MODEL: $err; check gh auth status, then rerun"; fi
  [ "$secrets_known" = 1 ] && { has "$secrets" OPENAI_API_KEY && ok "secret OPENAI_API_KEY exists" \
    || bad "the repository secret OPENAI_API_KEY is not set; add it (Settings > Secrets and variables > Actions)"; }
  [ "$secrets_known" = 1 ] && { has "$secrets" ARCH_RELEASE_CLIENT_ID && ok "secret ARCH_RELEASE_CLIENT_ID exists" \
    || bad "the repository secret ARCH_RELEASE_CLIENT_ID is not set; add the release app's Client ID (docs/updates.md, Changesets)"; }
  [ "$secrets_known" = 1 ] && { has "$secrets" ARCH_RELEASE_PRIVATE_KEY && ok "secret ARCH_RELEASE_PRIVATE_KEY exists" \
    || bad "the repository secret ARCH_RELEASE_PRIVATE_KEY is not set; add the release app's private key (docs/updates.md, Changesets)"; }
  branch="chore/release-notes-$(tr . - <<< "$next")"
  git ls-remote --exit-code --heads origin "$branch" > /dev/null; code=$?
  case "$code" in
    0) bad "the branch $branch already exists from an earlier run; merge or close its pull request and delete the branch" ;;
    2) ok "the branch $branch is free" ;;
    *) bad "cannot list origin's branches (git ls-remote exit $code, see above); check the network, then rerun" ;;
  esac
  prompt=$(python3 -I -B "$tree/scripts/release_notes.py" prompt 2>&1 > /dev/null) \
    && ok "the ranking prompt builds from the pending changesets" \
    || bad "scripts/release_notes.py prompt fails on develop: $(tail -n 1 <<< "$prompt"); fix the changeset it names in a PR to develop"
  # What the run does with the answer, tried in the temporary copy with one score for every changeset, so
  # that a limit or a name the scripts refuse shows here and not after the model has answered.
  if trial=$( (cd "$tree" && python3 -I -B scripts/release_notes.py sample > answer.json \
      && python3 -I -B scripts/release_notes.py apply answer.json && python3 -I -B scripts/changeset.py release) 2>&1); then
    ok "ranking all $pending changesets and writing the notes works in a temporary copy"
  else bad "ranking the changesets or writing the notes fails on develop ${develop:0:8}: $(tail -n 1 <<< "$trial"); fix the script or the changeset it names in a PR to develop"; fi
  reviewed notes
  echo "Only the run can show: the OpenAI key's quota (429) and whether the model's answer passes release_notes.py apply. Run it again if either fails; nothing is changed before the pull request opens."
else
  echo "Next step: Release (no changesets pending on develop ${develop:0:8})."
  version=$(sed -n 's/^version \(.*\); .*/\1/p' <<< "$status")
  if [ -z "$version" ]; then bad "changeset.py status names no current version; run it on develop to see why"
  elif grep -q "^### $version\$" "$tree/Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md"; then ok "the notes on develop are written for $version"
  else bad "WhatsNew.md on develop has no section for $version; run the Release notes workflow and merge its pull request first"; fi
  if [ "$develop" = "$main" ]; then bad "main is already at develop ${develop:0:8}, so there is nothing new to release; merge changes into develop first"
  elif git merge-base --is-ancestor "$main" "$develop"; then ok "main fast-forwards to develop ($(git rev-list --count "$main..$develop") commits)"
  else bad "main ${main:0:8} has commits develop lacks, so it cannot fast-forward; bring develop up to main through a pull request first"; fi
  if [ "$secrets_known" = 1 ]; then
    missing=0
    for name in ARCH_CHROMIUM_TOKEN ARCH_DEVELOPER_ID_P12 ARCH_DEVELOPER_ID_P12_PASSWORD ARCH_PROVISIONING_PROFILE ARCH_NOTARY_KEY ARCH_NOTARY_KEY_ID ARCH_NOTARY_ISSUER ARCH_SPARKLE_PRIVATE_KEY; do
      has "$secrets" "$name" || { bad "the repository secret $name is not set; add it with scripts/set_release_secrets.sh"; missing=1; }
    done
    [ "$missing" = 0 ] && ok "the eight release secrets exist"
  fi
  if ask api "repos/$REPO/branches/main/protection" --jq '[.required_pull_request_reviews != null, .restrictions != null, .required_status_checks != null, (.lock_branch.enabled // false)] | any'; then
    [ "$out" = false ] && ok "main's protection lets the workflow fast-forward it" \
      || bad "main's protection requires a pull request, a status check or a restriction, or locks it, so the workflow's push would be refused; remove those rules from main"
  else bad "cannot read main's protection: $err; check that gh is signed in with admin access to $REPO, then rerun"; fi
  if ask api "repos/$REPO/commits/$develop/check-runs" --jq '[.check_runs[] | select(.name == "Pull Request Verify") | .conclusion // "unfinished"] | unique | join(",")'; then
    case "$out" in
      success) ok "the Check run of develop ${develop:0:8} passed" ;;
      "" | *unfinished*) bad "the Check run of develop ${develop:0:8} has not finished; wait for it and rerun" ;;
      *) bad "the Check run of develop ${develop:0:8} did not pass ($out); open it in the Actions tab, fix the cause in a pull request and rerun" ;;
    esac
  else bad "cannot read the checks of develop ${develop:0:8}: $err; check gh auth status, then rerun"; fi
  if ask run list -R "$REPO" --workflow release.yml --status in_progress --json databaseId --jq '.[].databaseId'; then
    [ -z "$out" ] && ok "no Release run is in progress" || bad "Release run $(first "$out") is in progress; wait for it to finish, then rerun"
  else bad "cannot list the Release runs: $err; check gh auth status, then rerun"; fi
  reviewed release
  echo "Only the run can show: a macOS runner being available, the values of the signing, notary, and engine secrets (expiry), Apple's notarization, and the release build itself (swift build -c release, about 13 minutes)."
fi
exit "$failed"
