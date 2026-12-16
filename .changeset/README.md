# Changesets

Add one file here for each user-facing change. Start the file with front matter specifying `bump: major`, `minor`, or `patch`, then write the sentence users will see in Arch Changes after the update. Use `templates/feature.md` or `templates/fix.md` and follow `.claude/skills/changeset/SKILL.md`. Before a release, `scripts/changeset.py release` copies the pending entries into `Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md`, sets the version, and deletes the pending files (see Changesets in `docs/updates.md`).
