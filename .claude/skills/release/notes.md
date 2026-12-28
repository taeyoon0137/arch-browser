# Release notes: order, summary and corrections

Read this with [Releasing Arch](SKILL.md), step 2. Before a release the pending changesets are only ranked and summarized. Entries are not merged, dropped or rewritten.

## Order and summary

1. Rank the changesets for [the reader](../changeset/writing.md#the-reader), who already uses Arch and has just updated, by how much they benefit from each or how strongly they feel it. Changes to first launch and setup come last among the features: features before fixes, plain bug fixes last.
2. Write a summary users understand at a glance: one to three single-line items in each language, in the notes' [voice](../changeset/writing.md), saying only what the changesets say.

`scripts/release_notes.py` holds the prompt for both and checks the model's JSON answer as data before it changes a file: each pending changeset has one score from 0 to 1000, which sets the order, and the summary has single-line items in both languages.

## Files

`scripts/release_notes.py apply` prefixes each changeset's filename with its rank, as in `.changeset/03-keep-mac-awake.md`, or with three digits when 100 or more are pending, and writes the summary as `.changeset/00-summary.md`. `scripts/changeset.py` reads the files in filename order, features before fixes.

The summary file has `kind: summary` and no `bump`. Each of `## en` and `## ko` holds at most three `- ` items of one line each:

```markdown
---
kind: summary
---

## en

- <item>

## ko

- <item>
```

Arch Changes shows the list under Summary in a callout below the version number. A version without a summary has no callout.

## Correct the notes

Use this local path only when the maintainer asks to correct the order or the summary of the generated pull request. It runs the same prompt through `codex exec`.

1. Close the generated pull request and delete its branch.
2. On `chore/release-notes-<version>`, run `scripts/release_notes.py codex --out <file> --request "<correction>"`, with the correction in the maintainer's words.
3. Run `scripts/release_notes.py apply <file>`, then `scripts/changeset.py release`.
4. Open the result as one pull request ([updates](../../../docs/updates.md#changesets), [arch-pr skill](../arch-pr/SKILL.md)).
5. Continue at step 3 of [Releasing Arch](SKILL.md). The notes approval and the merge approval apply to the new pull request and the revision the maintainer saw.
