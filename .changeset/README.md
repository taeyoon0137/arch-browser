# Changesets

Each user-facing change adds one file here: front matter with `bump: major`, `minor`, or `patch`, then the sentence that Arch Changes shows after the update. `.claude/skills/changeset/SKILL.md` says how to write it. Before a release, `scripts/changeset.py release` writes the pending files into `Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md`, sets the version, and deletes them (`docs/updates.md`, Changesets).
