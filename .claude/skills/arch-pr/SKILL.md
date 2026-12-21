---
name: arch-pr
description: Use before writing, opening or updating an Arch pull request and again before merging. Review the actual change and both languages of its release notes for each PR, including drafts and stacks.
---

# Arch pull requests

Use the current checkout's instructions in `AGENTS.md` and the Workflow section of `README.md`. Follow the user's approvals for opening and merging separately.

## Review each change

1. Read the [changeset skill](../changeset/SKILL.md). Read the other skills that apply to this change. If a skill is unavailable in the picker, open its file directly.
2. Identify the exact base and head of each PR. Read `git diff BASE...HEAD` and the affected code in context. For a stack, compare each branch with its immediate parent. Derive what users will notice from the implementation and observed behavior before looking at the notes. Check the result against the request and flag any gaps.
3. Match each distinct user-visible change to its own entry under `.changeset/`. Check in both directions for omissions, unrelated fixes bundled together, duplicates, reversals and unsupported claims. For internal work, verify why no entry is needed. Apply this review regardless of branch or title type.
4. Read the English and Korean side by side. Check names, conditions and steps against the interface and string catalogs. Follow the skill for the bump, wording, guide, screenshots and credits. Inspect any images at full size. If notes are affected, run `python3 scripts/changeset.py status` and read both languages in `python3 scripts/changeset.py release --dry-run`. A passing parser cannot establish accuracy or coverage.
5. If the change adds, changes or removes a test, a hook rule, a script check or a workflow step, or changes code that an existing test guards, hold that test or check to **Keep automated tests and checks to the minimum** in `AGENTS.md`. For each one added or kept, name the serious failure and the edit it catches, and write both under **Verification**. Check that no existing test already fails on that edit. Check that the test neither waits on real time nor reaches outside its process, apart from the exception for `scripts/test_git_guard.py`. Before the pull request opens, have anything that falls short rewritten, or removed if it cannot be rewritten or guards no serious failure. If the user explicitly asked for a test or a check that falls short, keep it and say so under **Verification**. For each one removed, give its reason from `AGENTS.md`, or report the failure as unguarded. Note the time `swift test` reports and hold the suite to the limit in `AGENTS.md`.

Record this review in the private checklist of each PR (`AGENTS.md`, Account for every item in a review checklist; the changeset skill, Record the evidence). The commands under Before writing or publishing and Before merging prepare it and print its path, rows and fields; do not guess them. The rows are generated: fill them, and never add or remove one. Write each behavior from step 2 as its own observation, with its kind of evidence, in the `evidence` of the row that asks for it, including behaviors that have no changeset. For each entry from steps 3 and 4, record the screenshot decision with its reason, both languages and every image variant. For internal work, record why no entry is needed. The checklist makes no test, screenshot or check by hand mandatory. A row that does not apply is `pass` with the reason. A row you could not do stays `pending`, says what is missing, and goes to the user.

Resolve discrepancies before publishing or merging. Tell the user what you checked and any remaining gaps. Keep review notes out of the public PR unless they explain the decision or verification.

For new or revised changesets, follow **Show the user the finished changeset** in the changeset skill. Show both languages and every image for each affected entry. Obtain approval of the actual material before publishing it. A general request to open a PR does not establish that the user has seen the notes.

## Before writing or publishing

Complete the review above before drafting. Follow `.github/pull_request_template.md`. Write each PR's title and body in a file and run `python3 scripts/open_prs.py BRANCH=FILE ...` without `--open`. It succeeds while checklist rows are missing, prepares the private checklists, and changes nothing on GitHub. Check that the commits, scope and results you report match what the script checked. Fill every row except `approval:open`. Show the user the script's output with the scope, the check results and the changeset material. When the user approves, record that approval in `approval:open` with the material and revision they saw. It covers opening, not merging. Then run the same command with `--open`. If the script cannot run, or a step here cannot be done as written, stop and ask the user before anything is published (`AGENTS.md`, Decide what to trust).

## Before merging

Read this skill again. Fetch the published base, head, title and body for every PR that would merge. Compare them with the reviewed revisions and scope. Review any changed inputs again. If the earlier review is unavailable, perform it now. Include the full open prefix for `gh stack merge`.

Each PR that would merge has its own checklist: every member of a stack, and the generated release notes PR. Prepare them all with `python3 -B scripts/review.py merge NUMBER` at the highest approved head. It exits 1 while rows are missing; on a first run that is expected, not a reason to stop or ask. Review each PR against its own base and head. A complete checklist for one member, or for the stack as a whole, does not cover another. For the release notes PR, follow the release skill (Check the notes and get approval). When a base, head or changeset moved, the script asks for the affected rows again and keeps the evidence for the rest.

Verify that the published changesets and images match what the user approved. Show any unreviewed or changed material and wait for approval. Confirm merge approval covers that exact scope, and record it in the `approval:merge` row of each checklist. Rerun `scripts/review.py` until no row is missing. Then follow `AGENTS.md` and run `./scripts/check_pr.sh NUMBER` at the same head. It requires every checklist in its scope to be complete. If it cannot run in full, stop and ask before merging. Merge only the revision that the script printed after it passed. If the stack, text or revision moves, stop and check the new state first.
