---
name: arch-pr
description: Use before drafting, opening or updating an Arch pull request and again before merging, including drafts and stacks.
---

# Arch pull requests

Sole authority for opening and merging pull requests; each needs its own user approval. Commits, branch names, pushes and rebases follow [Branches](../../../AGENTS.md#branches). Checklists follow the [review rules](../../../AGENTS.md#account-for-every-item-in-a-review-checklist): take paths and fields from script output.

## Review each change

Applies to every PR, draft, update and stack member of any type. First read the [changeset skill](../changeset/SKILL.md).

1. Fix the exact base and head and read `git diff BASE...HEAD` with the affected code; in a stack, compare each branch with its immediate parent. Derive what users will notice from code and observed behavior before reading the notes. Flag gaps against the request.
2. Match each user-visible change to its own `.changeset/` entry, both ways: omissions, bundled fixes, duplicates, reversals, unsupported claims. A `Feat` or `Fix` PR adds one; for internal work verify why none is needed.
3. Read both languages side by side and every image at full size, per the changeset skill. If notes change, run `python3 scripts/changeset.py status` and read both languages of `python3 scripts/changeset.py release --dry-run`. A passing parser proves no accuracy or coverage.
4. For any test, hook rule, script check or workflow step added, changed, removed or guarding changed code, apply the [minimum rule](../../../AGENTS.md#keep-automated-tests-and-checks-to-the-minimum) with its exceptions. Under **Verification**, name the failure and edit each kept one catches, each removal's reason or unguarded failure, and any shortfall the user asked to keep; fix other shortfalls before opening. Note the `swift test` time.

Record it in each checklist per [Record the evidence](../changeset/SKILL.md#record-the-evidence): each behavior as its own observation with its evidence kind, including those without a changeset. Report what you checked and any gaps; keep review notes out of the public PR unless they explain the decision or verification.

Before publishing new or revised changesets, [show the user](../changeset/SKILL.md#show-the-user-the-finished-changeset) both languages and every numbered image and get approval; a request to open a PR is not it.

## Before writing or publishing

1. Write each title and body in a file. The title type matches the branch type; `Task(<ID>)` fits any branch. The body explains one decision under exactly **Decision**, **Why** and **Verification** ([template](../../../.github/pull_request_template.md)). The squash commit uses both.
2. Run `python3 scripts/open_prs.py BRANCH=FILE ...` without `--open`, for one PR or a stack. It validates, prepares the checklists, succeeds while rows are missing, and pushes nothing. Check that your report matches what it checked.
3. Fill every row except `approval:open`. Show the output, scope, check results and changeset material, then wait.
4. Record the approval in `approval:open` with the material and revision seen. It does not cover merging. Rerun the command with `--open`.

Never use `gh pr create`, `gh stack submit` or GitHub's website. If a step cannot run as written, stop and ask first ([Decide what to trust](../../../AGENTS.md#decide-what-to-trust)).

## Before merging

Merge only when the approval includes merging. Keep auto-merge off.

1. Reread this skill. Fetch the published base, head, title and body of every PR that would merge, including a stack's full open prefix. Review changed inputs again, or everything if the earlier review is unavailable.
2. Run `python3 -B scripts/review.py merge NUMBER` at the highest approved head. Exit 1 with rows missing is expected on a first run: fill them, do not stop or ask. Every stack member and the generated release notes PR ([release skill](../release/SKILL.md#3-check-the-notes-and-get-approval)) has its own checklist; none covers another.
3. Check published changesets and images against what the user approved; show changes and wait. Record approval of that exact scope in each `approval:merge` and rerun until no row is missing.
4. From a clean tree at the PR head, run once: `./scripts/check_pr.sh NUMBER --merge` for a single PR, or `./scripts/check_pr.sh NUMBER` then `gh stack merge` for a stack. Only the printed revision merges. Never run a bare `gh pr merge`: its message adds co-author lines the guard rejects.

If the script cannot run in full, stop and ask; never run its parts by hand. If the stack, text or revision moves, check the new state first. Run only required checks and reuse passing results; a PR event is no reason to rerun.
