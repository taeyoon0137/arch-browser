# Records

Part of [Working on Arch](../../AGENTS.md), which holds the rules for every task. Read this before naming code or products, writing user-facing text, adding an asset or making a user-facing change. The rule for updating documentation is in [AGENTS.md](../../AGENTS.md#maintain-the-record).

## Names and text

Use `ARCH*` for packages, `ARCHKit` for the core layer and `Arch` for the app. Localize user-facing text in its owning module following [localization](../localization.md). Do not create graphic assets or approximate a missing logo. Use an approved asset or leave a clearly identified placeholder pending the user's input.

Keep other browser product names out of code and documents except the README introduction, the DMG tribute, the import source definitions, interface and documentation including their plan and feature rows, the name of the device's own browser in Device Preview's iPad status bar, and the Web Store constants in `Packages/ARCH/Sources/Extensions/WebStore.swift` and [Web Store documentation](../web-store.md). Tests use the constants.

## Changesets and versions

Each user-facing change needs a changeset in `.changeset/`, and a `Feat` or `Fix` pull request adds one. Write it with the [`changeset` skill](../../.claude/skills/changeset/SKILL.md). Releases, release notes and version numbers follow the [`release` skill](../../.claude/skills/release/SKILL.md) and [updates](../updates.md#changesets).
