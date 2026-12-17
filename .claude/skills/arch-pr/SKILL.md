---
name: arch-pr
description: Use before writing, opening or updating an Arch pull request and again before merging. Review the actual change and both languages of its release notes for each PR, including drafts and gh stack operations.
---

# Arch pull requests

Use the current checkout's instructions in `AGENTS.md` and the Workflow section of `README.md`. Follow the user's approvals for opening and merging separately.

## Review each change

1. Read the [changeset skill](../changeset/SKILL.md). Read the other skills that apply to this change. If a skill is unavailable in the picker, open its file directly.
2. Identify the exact base and head of each PR. Read `git diff BASE...HEAD` and the affected code in context. For a stack, compare each branch with its immediate parent. Derive what users will notice from the implementation and observed behavior before looking at the notes. Check the result against the request and flag any gaps.
3. Match each distinct user-visible change to its own entry under `.changeset/`. Check in both directions for omissions, unrelated fixes bundled together, duplicates, reversals and unsupported claims. For internal work, verify why no entry is needed. Apply this review regardless of branch or title type.
4. Read the English and Korean side by side. Check names, conditions and steps against the interface and string catalogs. Follow the skill for the bump, wording, guide, screenshots and credits. Inspect any images at full size. If notes are affected, run `python3 scripts/changeset.py status` and read both languages in `python3 scripts/changeset.py release --dry-run`. A passing parser cannot establish accuracy or coverage.

Resolve discrepancies before publishing or merging. Tell the user what you checked and any remaining gaps. Keep review notes out of the public PR unless they explain the decision or verification.

For new or revised changesets, follow **Show the user the finished changeset** in the changeset skill. Show both languages and every image for each affected entry. Obtain approval of the actual material before publishing it. A general request to open a PR does not establish that the user has seen the notes.

## Before writing or publishing

Complete the review above before drafting. Follow `.github/pull_request_template.md` and run `python3 scripts/policy.py pr-text BRANCH "TITLE" BODY_FILE` with the final text for each PR. Check that the commits, scope and results you report match what you will submit. Use the reviewed text when creating or editing the PR, including with `gh stack submit`.

## Before merging

Read this skill again. Fetch the published base, head, title and body for every PR that would merge. Compare them with the reviewed revisions and scope. Review any changed inputs again. If the earlier review is unavailable, perform it now. Include the full open prefix for `gh stack merge`.

Verify that the published changesets and images match what the user approved. Show any unreviewed or changed material and wait for approval. Confirm merge approval covers that exact scope. Follow `AGENTS.md` and run `./scripts/check-pr.sh NUMBER` at the highest approved head. Merge only the checked revision with passing checks. If the stack, text or revision moves, stop and check the new state first.
