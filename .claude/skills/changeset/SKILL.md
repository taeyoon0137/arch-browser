---
name: changeset
description: Write, review or rewrite an Arch changeset in .changeset/, the English and Korean release note for a user-facing change. Use for every Feat or Fix pull request.
---

# Writing an Arch changeset

Changesets in `.changeset/` become the public notes in Arch Changes ([updates](../../../docs/updates.md#changesets)). Read [writing.md](writing.md) before writing or reviewing an entry's text. Read [screenshots.md](screenshots.md) only when an image is being made or assessed. Ranking, the summary (`00-summary.md`) and `scripts/release_notes.py` belong to the [release skill](../release/SKILL.md).

## Write the changeset

1. Add one changeset per user-facing change, on the same branch and pull request. A `Feat` or `Fix` pull request adds one besides `.changeset/README.md`. `scripts/open_prs.py` checks only that a `.md` file is added; the [arch-pr](../arch-pr/SKILL.md) review checks that every user-visible change is covered. Omit internal work users cannot notice (refactors, tests, scripts, documentation) and anything that changes nothing for [the reader](writing.md#the-reader). A significant performance improvement may have one.
2. Copy `.changeset/templates/feature.md` or `fix.md` into `.changeset/`, one file per change, named in lowercase hyphenated words, as in `keep-mac-awake.md`. Leave out the rank number.
3. Set `bump`: `minor` when users gain a feature, a setting, a command or a new place to find something, `patch` for a fix, `major` only when the maintainer requests a major release. The first release after 0.x is 1.0.0 regardless of the bumps.
4. Feature: in both `## en` and `## ko`, a `### ` title, one or two paragraphs and, only when the reader needs it, a [how-to guide](writing.md#the-how-to-guide). The script rejects a feature if either language lacks the title. Never repeat the page name, Arch Changes or the version heading in it.
5. Fix: one or two plain sentences per language, with the names shown in the interface. No title, screenshot or guide.
6. `## en` and `## ko` must say the same thing. Describe what the build does and check it against the code.

## Screenshots

Choose an image when the change matters to users and seeing it helps them recognize or use it. Show the experience itself: Arch Changes open for update announcements, the agents card expanded at the top right for a running agent. Put the path to the setting in the guide. A minor addition such as a list of licenses can use text alone.

Make this decision for every feature and state its reason, also when the answer is text alone. A feature with no image and no stated reason is an omission, not a decision. Recording the decision does not make any feature need a screenshot.

For an illustrated feature, set `image: <name>` and follow [screenshots.md](screenshots.md) for capture, framing, the Korean pair and `^ ` credit lines.

## Show the user the finished changeset

After writing or revising a changeset, show the user the complete English and Korean text together, with the guide and credits; the text alone when there is no screenshot.

For an illustrated entry, show every actual image that will ship, including reused ones: grouped by feature, labeled by language and appearance, numbered, with the full-size originals accessible. A single example cannot stand in for the other variants. If a preview fails to display, fix the delivery before requesting a decision.

Wait for explicit approval before publishing it in a pull request or merging it. Track which versions the user reviewed. After a revision, show the affected entry and its images again; keep approval for unchanged entries. If feedback is unclear, ask which image and detail the user means before changing an image or adding a design rule. Keep the review conversation out of public notes.

## Check before committing

- Read every sentence as a user who has never seen the code. Would they know what to try or what no longer happens?
- Run `scripts/changeset.py status` for the pending changes and resulting version, and `scripts/changeset.py release --dry-run` to read both languages as they will appear. No two entries may say the same thing.

## Record the evidence

The private review checklist ([review rules](../../../AGENTS.md#account-for-every-item-in-a-review-checklist)) asks, for each changeset, for what this skill already has you decide:

- The screenshot decision and its reason, for every feature.
- Each behavior the note promises, as its own observation with its kind of evidence. A note that covers two engines, several states or several guide steps promises several behaviors. One observation does not stand for the others.
- Both languages read side by side, with the interface names checked against the string catalogs.
- Every image that ships, by variant: light, dark, and the Korean pair when there is one. Each was inspected at full size, or the row stays `pending` and says which was not.
- The user's approval, with the versions of the text and images they saw, in the private approval row only, never in the notes or the pull request.
