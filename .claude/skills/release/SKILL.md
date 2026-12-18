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

## 2. Rank the changesets and write the summary

This step orders the changesets and writes `.changeset/00-summary.md`, and nothing else (`.claude/skills/changeset/SKILL.md`, Before a release). `scripts/release_notes.py` holds the prompt and checks the answer as data before it changes a file: the order names each pending changeset once, and the summary has one to three single-line items in English and Korean.

- Default path: the maintainer starts the Release notes workflow from the Actions tab. It sends the changesets' text to the OpenAI API once, with the repository secret `OPENAI_API_KEY` and the model the repository variable `OPENAI_MODEL` names, and opens a pull request to `develop` with the ranked files and the summary. Its commit is by `github-actions[bot]`, so merge it only with `./scripts/check-pr.sh <number> --merge` (`AGENTS.md`, Branches). If the run fails because a variable or the secret is missing, or the API answered 429 for a reached limit, report the run's message to the maintainer. The pull request's Check waits until the maintainer chooses Approve workflows to run.
- Local path: run `scripts/release_notes.py codex --out <file>`, with `--model <model>` to choose the model, from the repository root on a branch from `develop`. It runs `codex exec` with the same prompt and output schema, read-only and with stdin from `/dev/null`. When the maintainer asks for a correction to the notes, pass their words with `--request "<correction>"`; Codex may then edit only the pending changesets the correction names. Then run `scripts/release_notes.py apply <file>` and commit the result with `Chore: Rank the pending changesets and write the release summary`.

## 3. Check the notes and get approval

- Check that the order puts what matters most to users first and plain fixes last, and that the summary says only what the changesets say, in the same way in both languages. If Codex edited a changeset for a correction, compare it with the code as with any changeset.
- Run `scripts/changeset.py status` and `scripts/changeset.py release --dry-run`. Read the notes in both languages as they will appear in Arch Changes.
- Send the maintainer the order and the summary in both languages. Wait for approval. Apply any correction through the local path with `--request`.

## 4. Write the notes and verify the build

- Create a branch from `develop` and name it for the version, such as `chore/release-notes-1-0-0`. On that branch, run `scripts/changeset.py release`. The script writes both notes files, copies the screenshots, sets `VERSION`, and deletes the changesets (`docs/updates.md`, Changesets).
- Commit only the changes the command made. Use the commit message `Chore: Write the release notes for <version>`.
- Run `swift build` and `swift test`. Check the test run's own exit code and test count. Bundle the app with `./scripts/bundle_app.sh`, then open Arch Changes in an isolated review app to see the new version's notes as users will see them.
- Run `scripts/changeset.py check`. The release workflow runs this check too.
- Bring the commit into `develop` through a pull request as described in `AGENTS.md` under Branches. Show the maintainer the scope of the changes and the check results. Open the pull request after the maintainer approves. Use the commit message above as the pull request title. In the body, record the version under **Decision**, the reason for the release under **Why**, and the checks under **Verification**. Squash merge only if the maintainer also approves the merge. With a clean working tree at the pull request head, run `./scripts/check-pr.sh <number> --merge`, which merges the revision it checked with the pull request's title and body as the message. The script reuses passing results when the inputs are unchanged, so you do not need to repeat those checks.

## 5. Release after the final go-ahead

- Report the version, commit, and check results. Wait for the maintainer's final go-ahead.
- Then run `git fetch origin` followed by `git push origin refs/remotes/origin/develop:refs/heads/main`. The push fast-forwards `main` to the exact remote `develop` commit. The pre-push hook rejects any other revision. The push triggers the release workflow, which builds, notarizes, signs, and publishes the release. The release notice workflow follows.
- Check each workflow run no more than once every two minutes until it finishes. If a run fails, report the failed step and its log. Do not push or dispatch again without the maintainer's permission.
- Once the release is published, install it at `/Applications/Arch.app` on this Mac.
