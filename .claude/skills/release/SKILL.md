---
name: release
description: Use this skill to release Arch only when the maintainer explicitly requests a release. Start with the release notes. Each user-facing change comes with a changeset written from the templates. The agent checks for missing changesets. Before the release, the changesets are only ranked and given the summary shown in Arch Changes. Ship only after the maintainer approves the notes and gives the final go-ahead.
---

# Releasing Arch

A release publishes builds to every user. Start only when the maintainer explicitly requests a release, and ship only after their final go-ahead. The only actions in this procedure that publish builds are pushing to `main` and dispatching the release workflow (`docs/updates.md`, Release pipeline).

## 1. Check the pending changesets

Check that every user-facing change includes a changeset in `.changeset/` based on a template in `.changeset/templates/` (see With each change in `.claude/skills/changeset/SKILL.md`).

- Find the newest `v*` tag on `origin/main` with `git describe --tags --abbrev=0 --match 'v*' origin/main`. That tag marks the last release. Read every commit from that tag to `develop`. If a commit subject is unclear, read the changes themselves.
- If a changeset is missing, use the appropriate template and follow the changeset skill to write it now. Follow the screenshot guidance in the changeset skill and show the completed material to the user for review. Omit work users won’t notice, such as refactors, tests, scripts, and documentation. You may include a changeset for a significant performance improvement.
- Do not merge, drop, or rewrite the changesets. Each one is complete when its change lands. The next step only ranks them and writes the summary.

## 2. Write the notes on GitHub

The Release notes workflow does the whole step and opens one pull request; nothing in it runs on a local machine. It ranks the pending changesets, writes the summary (`.claude/skills/changeset/SKILL.md`, Before a release), runs `scripts/changeset.py release`, which writes both notes files, sets `VERSION`, and deletes the changesets, and opens `Chore: Write the release notes for <version>` from `chore/release-notes-<version>`. `scripts/release_notes.py` checks the model's answer as data before it changes a file.

- First run `./scripts/release_preflight.sh`. It checks, without changing anything, what would otherwise fail in the run and can be known beforehand, and names what only the run can show. Stop on any FAIL.
- Start it: `gh workflow run release-notes.yml -R taeyoon0137/arch-browser --ref develop`, or the maintainer chooses Run workflow in the Actions tab. The command prints the run's URL. Wait for that run with `gh run watch <run id> -R taeyoon0137/arch-browser --exit-status`.
- If the run fails, report its message and stop: a missing `OPENAI_MODEL` variable or `OPENAI_API_KEY` secret, a 429 from the API, or a branch `chore/release-notes-<version>` left by an earlier run. Do not work around it.
- The pull request is `github-actions[bot]`'s, so GitHub holds its Check run until the maintainer chooses Approve workflows to run on the pull request. Tell the maintainer; do not approve it yourself.
- When the maintainer asks for a correction to the order or the summary, close the pull request, delete its branch, and use the local path: `scripts/release_notes.py codex --out <file> --request "<correction>"`, then `scripts/release_notes.py apply <file>` and `scripts/changeset.py release` on `chore/release-notes-<version>`, as one pull request (`docs/updates.md`, Changesets).

## 3. Check the notes and get approval

- Read the pull request's diff: the new version's section in `WhatsNew.md` and `ko.lproj/WhatsNew.md`. Check that the order puts what matters most to users first and plain fixes last, and that the summary says only what the changesets say, in the same way in both languages.
- Send the maintainer the version, the order, and the summary in both languages, with the pull request's link. Wait for approval of the notes and of the merge.
- The notes change no Swift source, so this pull request needs no local build, test, or bundle. Seeing Arch Changes in a running app is the maintainer's choice, not a step.

## 4. Merge the notes

- Merge only with the maintainer's approval, either way:
  - The maintainer merges on GitHub with Squash and merge, leaving the message as GitHub fills it in.
  - With a checkout at the pull request head, run `./scripts/check-pr.sh <number> --merge` (`AGENTS.md`, Branches).
- The squash commit names `github-actions[bot]` as its author and in one `Co-authored-by` line. That line is the only co-author `scripts/policy.py` accepts.

## 5. Release after the final go-ahead

- Report the version, the commit on `develop`, and the Check result of the merge. Wait for the maintainer's final go-ahead.
- First run `./scripts/release_preflight.sh`. It checks, without changing anything, what would otherwise fail in the run and can be known beforehand, and names what only the run can show. Stop on any FAIL.
- Then start the release on GitHub: `gh workflow run release.yml -R taeyoon0137/arch-browser --ref develop`, or the maintainer chooses Run workflow on Release in the Actions tab. The run checks out the remote `develop` tip, stops if `scripts/changeset.py check` fails, fast-forwards `main` to that commit, and builds, notarizes, signs, and publishes it. The release notice workflow follows. Pushing `main` by hand (`git push origin refs/remotes/origin/develop:refs/heads/main`) still starts the same release; use one or the other, never both.
- Check each workflow run no more than once every two minutes until it finishes. If a run fails, report the failed step and its log. Do not push or dispatch again without the maintainer's permission.
- The installed Arch updates itself from the published release; installing it by hand is not part of the release.
