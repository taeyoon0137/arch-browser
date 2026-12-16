---
name: release
description: Use this skill to release Arch only when the maintainer explicitly requests a release. Start with the release notes. Each user-facing change comes with a changeset written from the templates. The agent checks for missing changesets. Codex then turns the changesets into the release notes, screenshots, and summary shown in Arch Changes. Ship only after the maintainer approves the notes and gives the final go-ahead.
---

# Releasing Arch

A release publishes builds to every user. Start only when the maintainer explicitly requests a release, and ship only after their final go-ahead. The only actions in this procedure that publish builds are pushing to `main` and dispatching the release workflow (`docs/updates.md`, Release pipeline).

## 1. Check the pending changesets

Check that every user-facing change includes a changeset in `.changeset/` based on a template in `.changeset/templates/` (see With each change in `.claude/skills/changeset/SKILL.md`).

- Find the newest `v*` tag on `origin/main` with `git describe --tags --abbrev=0 --match 'v*' origin/main`. That tag marks the last release. Read every commit from that tag to `develop`. If a commit subject is unclear, read the changes themselves.
- If a changeset is missing, use the appropriate template and follow the changeset skill to write it now. Include screenshots for a feature. Omit work users won’t notice, such as refactors, tests, scripts, and documentation. You may include a changeset for a significant performance improvement.
- Do not merge, rank, or polish the changesets at this stage. Codex does that in the next step.

## 2. Have Codex write the release notes

From the repository root, give the list to Codex using the default model and medium reasoning. The screenshots need screen capture, which the `workspace-write` sandbox blocks, so Codex runs with full access.

```bash
codex exec -c model_reasoning_effort=medium --sandbox danger-full-access "<prompt>" </dev/null
```

Tell Codex to follow `.claude/skills/changeset/SKILL.md`, which sets all the rules for the release notes. Codex then follows these steps.

1. Merge related entries and drop changes too small to mention.
2. Rank the remaining changes by how much they benefit or matter to users. Put plain bug fixes last.
3. Write the changesets in `.changeset/` in ranked order. Introduce each change to the public in English and Korean. Capture the screenshots the skill requires in both languages. Write a summary at the top as a bullet list of at most three lines.

Codex may read only the changeset skill, `.changeset/`, the string catalogs that contain the interface labels, and anything the screenshot rules require to build and run the review app. If Codex cannot complete a step, such as capturing a screenshot, it stops and identifies the step and the reason. The agent reports this to the maintainer without trying another way to complete the step.

## 3. Check the notes and get approval

- Compare each changeset with the entries it replaces and with the code. Verify that all facts are unchanged, nothing has been added, the build behaves as described, and both languages say the same thing. Review each screenshot at full size against the skill’s screenshot rules.
- Run `scripts/changeset.py status` and `scripts/changeset.py release --dry-run`. Read the notes in both languages as they will appear in Arch Changes.
- Send the maintainer the notes in both languages and every screenshot with a Korean caption. Wait for approval. Follow the same steps to apply any corrections from the maintainer.

## 4. Write the notes and verify the build

- Create a branch from `develop` and name it for the version, such as `chore/release-notes-1-0-0`. On that branch, run `scripts/changeset.py release`. The script writes both notes files, copies the screenshots, sets `VERSION`, and deletes the changesets (`docs/updates.md`, Changesets).
- Commit only the changes the command made. Use the commit message `Chore: Write the release notes for <version>`.
- Run `swift build` and `swift test`. Check the test run's own exit code and test count. Bundle the app with `./scripts/bundle_app.sh`, then open Arch Changes in an isolated review app to see the new version's notes as users will see them.
- Run `scripts/changeset.py check`. The release workflow runs this check too.
- Bring the commit into `develop` through a pull request as described in `AGENTS.md` under Branches. Show the maintainer the scope of the changes and the check results. Open the pull request after the maintainer approves. Use the commit message above as the pull request title. In the body, record the version under **Decision**, the reason for the release under **Why**, and the checks under **Verification**. Squash merge only if the maintainer also approves the merge. With a clean working tree at the pull request head, run `./scripts/check-pr.sh <number>` and use the revision it prints in `gh pr merge <number> --squash --match-head-commit <revision>`. The script reuses passing results when the inputs are unchanged, so you do not need to repeat those checks.

## 5. Release after the final go-ahead

- Report the version, commit, and check results. Wait for the maintainer's final go-ahead.
- Then run `git fetch origin` followed by `git push origin refs/remotes/origin/develop:refs/heads/main`. The push fast-forwards `main` to the exact remote `develop` commit. The pre-push hook rejects any other revision. The push triggers the release workflow, which builds, notarizes, signs, and publishes the release. The release notice workflow follows.
- Check each workflow run no more than once every two minutes until it finishes. If a run fails, report the failed step and its log. Do not push or dispatch again without the maintainer's permission.
- Once the release is published, install it at `/Applications/Arch.app` on this Mac.
