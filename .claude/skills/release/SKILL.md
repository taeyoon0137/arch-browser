---
name: release
description: Release Arch. Use only when the maintainer explicitly requests a release, or asks to correct the order or summary of generated release notes.
---

# Releasing Arch

A release publishes builds to every user. Start only on the maintainer's explicit release request. Ship only after their final go-ahead. Only pushing `main` and dispatching the release workflow publish builds ([updates](../../../docs/updates.md), Release pipeline).

Run commands from the repository root. Each stage has a private checklist: fill it by the [review rules](../../../AGENTS.md#account-for-every-item-in-a-review-checklist). `scripts/review.py` exits 1 while rows are missing; on a first run that is expected. Approval of the notes covers neither the merge nor the release.

## 1. Check the pending changesets

1. Run `git fetch origin --tags`, then `python3 -B scripts/review.py notes`. It builds this stage's checklist from the commits since the last release and the pending changesets.
2. The last release is `git describe --tags --abbrev=0 --match 'v*' origin/main`. Read every commit from that tag to `develop`; if a subject is unclear, read the change. Account for every merged pull request and commit, internal ones included: its changeset, or the reason it needs none.
3. Read each original changeset as its pull request merged it: both languages, guide, credits, every image variant, the screenshot decision with its reason, and the evidence for each promised behavior, labeled by kind. The script reuses a pull request's checklist found in the review folder; otherwise do that review now. Never fill a row from memory.
4. Close every gap before the release, as its own reviewed change that the user sees: a missing entry, language or image variant, a screenshot decision with no reason, or a promise the build does not keep. Write a missing changeset from its template by the [changeset skill](../changeset/SKILL.md), including its screenshot guidance, and show the finished material to the user. Leave out work users won't notice (refactors, tests, scripts, documentation); a significant performance improvement may have one.
5. A gap you cannot close stays `pending` with what is missing and goes to the maintainer. Never set it to `pass`.
6. Otherwise do not merge, drop or rewrite changesets. Each is complete when its change lands. Step 2 only ranks them and writes the summary ([rules and formats](notes.md)).

## 2. Write the notes on GitHub

The Release notes workflow does this whole step; nothing runs locally. It ranks the changesets, writes the summary, runs `scripts/changeset.py release` (both notes files, `VERSION`, deletes the changesets) and opens `Chore: Write the release notes for <version>` from `chore/release-notes-<version>`.

1. Fill the step 1 checklist, with the maintainer's request in `approval:notes`. Rerun `python3 -B scripts/review.py notes` until no row is missing.
2. Run `./scripts/release_preflight.sh`. It changes nothing, checks what can be known beforehand, names what only the run can show, and requires the complete checklist. Stop on any FAIL.
3. Start it: `gh workflow run release-notes.yml -R taeyoon0137/arch-browser --ref develop`, or the maintainer chooses Run workflow in the Actions tab. The command prints the run's URL. Wait with `gh run watch <run id> -R taeyoon0137/arch-browser --exit-status`.
4. If the run fails, report its message and stop. Known causes: a missing `OPENAI_MODEL` variable or `OPENAI_API_KEY` secret, a 429 from the API, a `chore/release-notes-<version>` branch left by an earlier run. Do not work around it.
5. The release app opens the pull request, so its Check run starts by itself. If GitHub shows Approve workflows to run, the app's token was not used: stop and report it ([updates](../../../docs/updates.md#changesets)).

When the maintainer asks to correct the order or the summary, follow [Correct the notes](notes.md#correct-the-notes).

## 3. Check the notes and get approval

1. Read the pull request's diff, not the dry run: the new version's section in `WhatsNew.md` and `ko.lproj/WhatsNew.md`.
2. Check the order (what matters most to users first, plain fixes last) and the summary (only what the changesets say, the same in both languages).
3. Compare the written section with the step 1 originals in both files: every changeset appears once per language with text, guide and credits unchanged, nothing added or dropped, and every named image is among the files that ship, in each variant its entry has.
4. Prepare the pull request's own checklist with `python3 -B scripts/review.py merge <number>` ([arch-pr skill](../arch-pr/SKILL.md)) and record that comparison in the row that asks for it.
5. Send the maintainer the version, the order, the summary in both languages and the pull request link. Wait for approval of the notes and of the merge. Record the merge approval in `approval:merge` with what the maintainer saw.

The notes change no Swift source: no local build, test or bundle. Seeing Arch Changes in a running app is the maintainer's choice, not a step.

## 4. Merge the notes

Complete the checklist first, then merge only with the maintainer's approval, either way:

- The maintainer merges on GitHub with Squash and merge, leaving the message as GitHub fills it in.
- An agent merges only with `./scripts/check_pr.sh <number> --merge` from a checkout at the pull request head ([Branches](../../../AGENTS.md#branches)).

If the script stops or cannot run in full, report it and wait. Do not ask for a GitHub merge instead: the maintainer's merge is not a way past the script.

The squash commit names `github-actions[bot]` as author and in one `Co-authored-by` line, the only co-author `scripts/git_guard.py` accepts.

## 5. Release after the final go-ahead

1. Report the version, the `develop` commit and the merge's Check result. Wait for the final go-ahead.
2. Run `git fetch origin --tags`, then `python3 -B scripts/review.py release`. It prepares the checklist for the exact `develop` commit, asks again only for rows whose inputs changed since step 3 and keeps the rest. Fill them, record the go-ahead in `approval:release` with its version and commit, and rerun until no row is missing.
3. Run `./scripts/release_preflight.sh`. Stop on any FAIL.
4. Start the release one way, never both:
   - `gh workflow run release.yml -R taeyoon0137/arch-browser --ref develop`, or the maintainer chooses Run workflow on Release. The run fast-forwards `main` to the remote `develop` tip, then builds, notarizes, signs and publishes it. The release notice workflow follows.
   - `git push origin refs/remotes/origin/develop:refs/heads/main` starts the same release.

   Neither is a way past a FAIL or an incomplete checklist.
5. Check each run at most once every two minutes. If one fails, report the failed step and its log. Do not push or dispatch again without the maintainer's permission.
6. When both runs finish, read the published release once: it names the reported version and commit, and its notes and assets are those approved in step 3. No checklist row covers this; report the result and any difference in the conversation.

Do not install or launch anything. The installed Arch updates itself from the published release.
