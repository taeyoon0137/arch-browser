---
name: release
description: Use this skill to release Arch only when the maintainer explicitly requests a release. Start with the release notes. Each user-facing change comes with a changeset written from the templates. The agent checks for missing changesets. Before the release, the changesets are only ranked and given the summary shown in Arch Changes. Ship only after the maintainer approves the notes and gives the final go-ahead.
---

# Releasing Arch

A release publishes builds to every user. Start only when the maintainer explicitly requests a release, and ship only after their final go-ahead. The only actions in this procedure that publish builds are pushing to `main` and dispatching the release workflow (`docs/updates.md`, Release pipeline).

## 1. Check the pending changesets

Check that every user-facing change includes a changeset in `.changeset/` based on a template in `.changeset/templates/` (see With each change in `.claude/skills/changeset/SKILL.md`).

- Find the newest `v*` tag on `origin/main` with `git describe --tags --abbrev=0 --match 'v*' origin/main`. That tag marks the last release. Read every commit from that tag to `develop`. If a commit subject is unclear, read the changes themselves.
- Run `git fetch origin --tags`, then `python3 -B scripts/review.py notes`. It builds the private checklist for this stage from those commits and the pending changesets, and prints its path and the rows still missing (`AGENTS.md`, Account for every item in a review checklist). It exits 1 while rows are missing; on a first run that is expected, not a reason to stop or ask. Take file names and fields from its output.
- Account for every merged pull request and commit in the range, internal ones included: each has its changeset, or the reason it needs none.
- Read each original changeset as its pull request merged it: both languages, the guide and credits, every image variant, the screenshot decision with its reason, and the evidence for each behavior it promises, labeled by kind (the changeset skill, Record the evidence). The script reuses a pull request's checklist when it is in the review folder. Otherwise do that review now. Never fill a row from memory.
- Correct every gap before the release, as its own reviewed change that the user sees: a missing entry, a missing language or image variant, a screenshot decision with no reason, or a promise the build does not keep. Such a correction is the only reason to change a changeset at this step. A gap you cannot close stays `pending` in its row, with what is missing, and goes to the maintainer. It is never set to `pass`.
- If a changeset is missing, use the appropriate template and follow the changeset skill to write it now. Follow the screenshot guidance in the changeset skill and show the completed material to the user for review. Omit work users won’t notice, such as refactors, tests, scripts, and documentation. You may include a changeset for a significant performance improvement.
- Do not merge, drop, or rewrite the changesets. Each one is complete when its change lands. The next step only ranks them and writes the summary.

## 2. Write the notes on GitHub

The Release notes workflow does the whole step and opens one pull request; nothing in it runs on a local machine. It ranks the pending changesets, writes the summary (`.claude/skills/changeset/SKILL.md`, Before a release), runs `scripts/changeset.py release`, which writes both notes files, sets `VERSION`, and deletes the changesets, and opens `Chore: Write the release notes for <version>` from `chore/release-notes-<version>`. `scripts/release_notes.py` checks the model's answer as data before it changes a file.

- Fill the checklist from step 1, including the maintainer's request in `approval:notes`, and rerun `python3 -B scripts/review.py notes` until no row is missing. Then run `./scripts/release_preflight.sh`. It checks, without changing anything, what would otherwise fail in the run and can be known beforehand, and names what only the run can show. Stop on any FAIL. It also requires that checklist to be complete.
- Start it: `gh workflow run release-notes.yml -R taeyoon0137/arch-browser --ref develop`, or the maintainer chooses Run workflow in the Actions tab. The command prints the run's URL. Wait for that run with `gh run watch <run id> -R taeyoon0137/arch-browser --exit-status`.
- If the run fails, report its message and stop: a missing `OPENAI_MODEL` variable or `OPENAI_API_KEY` secret, a 429 from the API, or a branch `chore/release-notes-<version>` left by an earlier run. Do not work around it.
- The release app opens the pull request, so its Check run starts on its own. If GitHub shows Approve workflows to run on it, the app's token was not used: stop and report it (`docs/updates.md`, Changesets).
- When the maintainer asks for a correction to the order or the summary, close the pull request, delete its branch, and use the local path: `scripts/release_notes.py codex --out <file> --request "<correction>"`, then `scripts/release_notes.py apply <file>` and `scripts/changeset.py release` on `chore/release-notes-<version>`, as one pull request (`docs/updates.md`, Changesets).

## 3. Check the notes and get approval

- Read the pull request's diff: the new version's section in `WhatsNew.md` and `ko.lproj/WhatsNew.md`. Check that the order puts what matters most to users first and plain fixes last, and that the summary says only what the changesets say, in the same way in both languages.
- Compare the section actually written with the originals from step 1, in both files. Every changeset appears once in each language with its text, guide and credits unchanged, nothing is added or dropped, and every image the section names is among the files that ship, in each variant its entry has. Read the files in the diff, not the dry run.
- The generated pull request has its own review checklist (the arch-pr skill, Before merging). Prepare it with `python3 -B scripts/review.py merge <number>` and record that comparison in the row that asks for it.
- Send the maintainer the version, the order, and the summary in both languages, with the pull request's link. Wait for approval of the notes and of the merge. Record the merge approval in that checklist's `approval:merge` row with what the maintainer saw. Approval of the notes covers neither the merge nor the release.
- The notes change no Swift source, so this pull request needs no local build, test, or bundle. Seeing Arch Changes in a running app is the maintainer's choice, not a step. The checklist does not change that.

## 4. Merge the notes

- Merge only with the maintainer's approval, either way:
  - The maintainer merges on GitHub with Squash and merge, leaving the message as GitHub fills it in.
  - With a checkout at the pull request head, run `./scripts/check_pr.sh <number> --merge` (`AGENTS.md`, Branches). This is the only way an agent merges. The script requires the pull request's complete checklist.
- The maintainer's own merge is not a way past the script. Complete the checklist before asking for the merge either way. If the script stops or cannot run in full, report it and wait. Do not ask for a merge on GitHub instead.
- The squash commit names `github-actions[bot]` as its author and in one `Co-authored-by` line. That line is the only co-author `scripts/git_guard.py` accepts.

## 5. Release after the final go-ahead

- Report the version, the commit on `develop`, and the Check result of the merge. Wait for the maintainer's final go-ahead.
- After the go-ahead, run `git fetch origin --tags`, then `python3 -B scripts/review.py release`. It prepares the release checklist for the exact `develop` commit, asks again only for the rows whose inputs changed since step 3, and keeps the evidence for the rest. Rows missing on this first run are expected. Fill them, record the final go-ahead in `approval:release` with the version and commit it covers, and rerun until no row is missing. Then run `./scripts/release_preflight.sh`. It checks, without changing anything, what would otherwise fail in the run and can be known beforehand, and names what only the run can show. Stop on any FAIL.
- Then start the release on GitHub: `gh workflow run release.yml -R taeyoon0137/arch-browser --ref develop`, or the maintainer chooses Run workflow on Release in the Actions tab. The run checks out the remote `develop` tip, fast-forwards `main` to that commit, and builds, notarizes, signs, and publishes it. The release notice workflow follows. Pushing `main` by hand (`git push origin refs/remotes/origin/develop:refs/heads/main`) still starts the same release; use one or the other, never both. Neither is a way past a FAIL or an incomplete checklist: run the preflight first in both cases.
- Check each workflow run no more than once every two minutes until it finishes. If a run fails, report the failed step and its log. Do not push or dispatch again without the maintainer's permission.
- When both runs have finished, check the published release once, briefly: it names the reported version and commit, and its notes and assets are the ones approved in step 3. Read the published release. Do not install or launch anything for this. The checklist has no row for this check: report the result, and any difference, to the maintainer in the conversation.
- The installed Arch updates itself from the published release; installing it by hand is not part of the release.
