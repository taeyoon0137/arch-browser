<!--
  README.md is generated from resources/README.preset.md.
  Edits made directly to README.md are lost on regeneration.
  To change the content, edit resources/README.preset.md and run ./scripts/readme_update.sh.
-->

<!-- Hero Image -->
<!--
  The hero image comes from resources/readme-hero.preset.svg, which draws Arch's logo and its light for both appearances.
  After changing it, run ./scripts/readme_update.sh; it writes resources/readme-hero.svg.
-->
<p align="center">
  <a href="${repositoryUrl}">
    <img src="../resources/readme-hero.svg" alt="Arch’s logo over a soft pink and violet light" width="100%" />
  </a>
</p>

<h1 align="center">Arch</h1>
<p align="center">Arch. Outlasting.</p>

<p align="center">
  <a href="../docs/plan.md"><img src="https://img.shields.io/badge/status-early-4D24E2" alt="status: early" /></a>
  <a href="https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/"><img src="https://img.shields.io/badge/In%20Loving%20Memory-Arc%20Browser%20%C2%B7%20Dec%2022%2C%202026-555555?labelColor=F54F8D" alt="In Loving Memory: Arc Browser, December 22, 2026" /></a>
</p>
<p align="center">
  <a href="https://www.swift.org/"><img src="https://img.shields.io/badge/Swift-%23F05138?logo=swift&logoColor=%23FFFFFF" alt="Swift" /></a>
  <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-%23000000?logo=apple&logoColor=%23FFFFFF" alt="macOS" /></a>
  <a href="https://www.chromium.org/"><img src="https://img.shields.io/badge/Chromium-%234285F4?logo=googlechrome&logoColor=%23FFFFFF" alt="Chromium" /></a>
</p>

Arch is inspired by [Arc](https://arc.net). We deeply regret that Arc's service ends on December 22, 2026. Arch started as an open-source home for the features we loved in Arc, so that the features we need can arrive quickly and anyone can customize the browser for themselves. Its defining features from the start are WebKit support alongside Chromium and the fullest possible use of Apple's native APIs.

We also recommend [Dia](https://www.diabrowser.com), the new browser from the team behind Arc, and we are cheering them on.

- [🧭 Role](#-role)
- [🚀 Getting started](#-getting-started)
- [🌿 Working on Arch](#-working-on-arch)
- [📚 Docs](#-docs)
- [🛠️ Scripts](#️-scripts)
- [🗂️ Repository structure](#️-repository-structure)

<a id="role"></a>

## 🧭 Role

Arch is a sidebar-first macOS browser with its own implementation: Personas with their own spaces, favorite tabs, split view, a command bar, plugins, media controls, and your own agents working with your tabs.

The core goals are:

- Build on Arch's own implementation and shared components. `docs/features.md` lists the planned features and the status of each.
- Use Chromium packaged through the Chromium Embedded Framework (CEF) as the primary engine. Use WebKit as the secondary engine. Support both through one engine protocol. Allow engine switching per profile and per tab.
- Keep features lightweight. Delegate autofill to Apple Passwords or 1Password. On both engines, use macOS system frameworks for every part of the platform user experience.
- Run no servers. Use iCloud or other replacements for sync and other features that need a server.
- Offer AI features through providers the user connects with an API key or a signed-in command-line tool. The user chooses a provider and model for each feature. Ship no model or account.

Out of scope:

- Our own hosted services, including accounts, sync servers, and telemetry.
- A built-in password or payment manager.
- Distribution outside the repository's GitHub Releases, which Arch checks for updates.

<a id="getting-started"></a>

## 🚀 Getting started

[Download Arch for macOS (DMG)](https://github.com/taeyoon0137/arch-browser/releases/latest).

The repository contains the engine abstraction, the WebKit adapter, the Chromium adapter built on the Chromium Embedded Framework (CEF), the first feature modules (`Agent`, `AgentControl`, `AI`, `Browsing`, `Controls`, `Events`, `Extensions`, `History`, `Hooks`, `Import`, `Onboarding`, `Plugins`, `Preferences`, `Sync`, and `Terminal`), the `Arch` app shell, and `arch-cli`, the agents' command-line tool. Feature modules are written one feature at a time, using `docs/features.md`.

Download the pinned CEF distribution once, build every target, then assemble the app bundle. The Chromium engine runs only from the bundle.

```bash
./scripts/setup_cef.sh
swift build
./scripts/bundle_app.sh
open build/Arch.app
```

The bridge needs the experimental DevTools, picture-in-picture, extension runtime, notification, password AutoFill, link referrer, audio observer, audible state, Web Authentication, federated sign-in, off-the-record context, user style sheet, and form control APIs listed under Engine Plan in `docs/plan.md`. The pinned `arch-8078-25` includes these engine changes and the isolated script worlds that page scripts use. To try a local build of `arch-8078` before its release, install it with `ARCH_CEF_ARCHIVE=<path to the archive> ./scripts/setup_cef.sh`.

A bundle uses Sparkle to check the repository's GitHub Releases for updates once a day, at launch and activation, and when a release notice arrives, after the update signing key is set. `docs/updates.md` covers the key, releases with `./scripts/release_app.sh`, and notarization.

Before making changes, enable the repository's push hook as described in [Working on Arch](#workflow).

### Start a task from a tab

1. Right-click an open web tab or pinned tab in the sidebar, choose **Ask Agent About This Tab…**, and type your question. The tab you were reading stays selected. For a question from the command palette, the **Ask Agent** row shows which page it will share. If you close the panel during setup, return to the same space and choose **View ▸ Show Agent Panel** to resume your draft.
2. If the draft shows **Open Providers**, add an HTTP model with tool calling or a Claude Code or Codex preset. For a preset, sign in through Arch’s terminal. Return to the draft, review the tab and model, and choose **Start**. If the agent asks a question, choose a suggested answer, enter your own, or cancel.
3. Open **Shared Tabs** in the session to add or remove a tab. If the agent requests a tab, review the address in the panel before choosing **Share**. To continue a question from the page reader, choose **Continue as Agent Task**. The reader excerpt is shared unless you turn it off; you can preview it before starting.

<a id="workflow"></a>

## 🌿 Working on Arch

Start from `develop`. Enable the local push hook in every clone. `./scripts/check_pr.sh` also uses the GitHub CLI.

```bash
git config core.hooksPath .githooks
git switch develop
git pull --ff-only
git switch -c fix/active-tab-focus
```

Run `./scripts/verify.sh` to check your working changes. Use `--since <base>` to include committed changes since the branch point. [Choose checks by risk](#checks) and reuse local results when the inputs are unchanged.

| Step | Rule |
| --- | --- |
| Branch | Use `feat/`, `fix/`, `refactor/`, `test/`, `docs/`, or `chore/` followed by a lowercase, hyphenated name. Keep history linear. |
| Approval | Get the maintainer's explicit approval for the scope of each commit, history rewrite, and push. |
| Commit | Use an English title such as `Fix: Keep the active tab focused`, or `Task(I.1.1): Verify the baseline` for planned work. Capitalize the type and the first word of the summary. |
| Pull request | Show the maintainer what changed and the results of local checks. Get explicit approval for each pull request. Target `develop` directly or through a stack. Match the type in the title to the branch type. Explain one decision under **Decision**, **Why**, and **Verification**. Open it with `scripts/open_prs.py`. |
| Merge | Run `./scripts/check_pr.sh NUMBER` with a clean working tree at the pull request head. Once the maintainer approves the merge, run `./scripts/check_pr.sh NUMBER --merge`. It squash merges the checked revision with the pull request's title and body as the commit message. GitHub deletes the work branch after the merge. |
| Release | Push the exact remote `develop` commit to `main` with `git push origin refs/remotes/origin/develop:refs/heads/main` only when a release is requested. Never create a separate release commit on `main`. |

Write code, commit messages, and pull requests in English. Commits are the authoritative record of decisions. Read them with `git log origin/develop`. If the hook rejects a push, the rejection message comes from [`scripts/git_guard.py`](../scripts/git_guard.py).

Before opening a pull request, write its title on the first line of a file, then a blank line and the body. Run `python3 scripts/open_prs.py BRANCH=FILE` to check the branch, title, body, changeset and commit authors. Without `--open` it changes nothing. Once the maintainer approves, run the same command with `--open` to push the branch and open the pull request with exactly that text. Before merging, [`scripts/check_pr.sh`](../scripts/check_pr.sh) runs the local checks and then verifies the target and revisions.

### Stacked pull requests

1. Create the first branch from `develop` and each next branch from the one before it, one decision per branch. [GitHub's CLI extension](https://github.com/github/gh-stack) links and merges the stack.
2. Run `python3 scripts/open_prs.py BRANCH=FILE ...` with the branches from the bottom of the stack to the top and show its result. Once the maintainer approves the push and each pull request, run the same command with `--open`. It pushes the branches, opens each pull request against the branch below it with the checked title and body, and links them into a stack. Do not use `gh stack submit`: without an interactive terminal it replaces the titles and bodies with generated ones.
3. **Get separate merge approval for all open pull requests from the bottom of the stack through the selected pull request.** Check out the highest approved pull request and run `./scripts/check_pr.sh NUMBER` once. The script checks the pull request order and commit SHAs and reuses local results for unchanged inputs. Leave auto-merge off. A [stack squash](https://docs.github.com/en/pull-requests/reference/stacked-pull-requests#merge-methods) leaves one commit per pull request on `develop`.

### Parallel branches

Work branches and pull requests can fall behind `develop`. If a published work branch falls behind, save its remote SHA before rebasing. Run the last command only after the rebase succeeds and before you make any more commits.

```bash
git fetch --prune origin
expected=$(git rev-parse "refs/remotes/origin/$(git branch --show-current)")
git rebase origin/develop
python3 scripts/git_guard.py push-rebased "$expected"
```

The helper uses the local reflog to verify the previous branch tip and pushes with an explicit `--force-with-lease`. It also refuses the push if the rebase lost a published change: merged back in memory, the published tip must add nothing, and where that merge conflicts, the rebase may add lines but not remove published ones. Files where replaying the published branch onto the new base conflicts are not compared, because a conflict resolved by hand looks like a drop. To drop published content, remove it in an ordinary commit and push that before you rebase. The comparison needs Git 2.40 or newer. If someone else has pushed to the branch, stop and integrate that work. The hook runs the same checks and rejects other history rewrites. Immediately before an approved squash, `./scripts/check_pr.sh NUMBER` checks the base and head SHAs after local verification. Merge only the revision the script prints.

<a id="checks"></a>

### Choose checks by risk

Start with no tests. An automated test or check stays only when it guards a serious failure that reading the change cannot reliably catch: lost or corrupted user data, a page, extension, plugin, agent or outside program that reads or does what the user did not allow, data that crosses between Personas or leaves a private window, a release that cannot install or update, or published work in Git that is deleted or rewritten. A guard that a reviewer can read whole in one place gets no test, even on a permission boundary. Test each failure once, where it surfaces. A Swift test stays inside its process and never waits on real time, loads a page, starts a process or reaches the network or your profile, and the whole suite stays under one second. Conventions such as commit and pull request titles, branch names and Markdown style have no script. [`AGENTS.md`](../AGENTS.md) holds the full rule under Keep automated tests and checks to the minimum.

`./scripts/verify.sh` compares the working tree with `HEAD`, including staged and new files. Use `./scripts/verify.sh --since <base>` for a branch. For a stack, use the branch directly below the change as the base.

| Changed area | Local check |
| --- | --- |
| Git guard and the push hook | `scripts/test_git_guard.py` protects branch history and peer commits in a temporary repository |
| Swift sources, tests, the package manifest or its resolved versions, or `scripts/setup_cef.sh` | `swift test`. This builds every target first. |

`./scripts/verify.sh` runs nothing else. Review Markdown, the regenerated README and changesets by reading them. `./scripts/check_page_reads.py` is the only scripted check of a real engine. Run it by hand on the debug bundle when Chromium's page reads change.

`./scripts/check_pr.sh` reuses successful local results when their inputs and tool versions match. It always verifies the current base and head. A failure that only the running app, a real engine or a device can show is checked by hand in the bundle, and only when the change touches what the check guards. No check by hand is a routine step of a change, a pull request or a release (`AGENTS.md`, Keep automated tests and checks to the minimum).

No workflow runs for a pull request or for a push to a work branch. GitHub runs only the release workflows.

<a id="docs"></a>

## 📚 Docs

- [`AGENTS.md`](../AGENTS.md) guides coding agents through scope, implementation, checks and delivery. `CLAUDE.md` links to the same file.
- [`DESIGN.md`](../DESIGN.md) defines the visual language, interaction patterns and measured control sizes for UI work.
- [`docs/plan.md`](../docs/plan.md) maps product goals, implementation notes, regression cases and open work.
- [`docs/engine-protocol.md`](../docs/engine-protocol.md): the protocols in `ARCHEngine`, adapter modules, capability tiers, and engine switching.
- [`docs/features.md`](../docs/features.md): planned features with the implementation approach and status of each.
- [`docs/sync.md`](../docs/sync.md): the sync design: CloudKit record types, conflict handling, offline behavior, and what never syncs.
- [`docs/remote-tabs.md`](../docs/remote-tabs.md): other Macs' open tabs in the sidebar, the local switch, publishing and expiry, and the CloudKit schema to deploy.
- [`docs/windows-personas.md`](../docs/windows-personas.md): multiple windows, private windows, the small window, and Personas, with the implementation order.
- [`docs/plugins.md`](../docs/plugins.md): the plugin system design: kinds, contributions, permissions, sandboxing, lifecycle, storage, and the Swift API.
- [`docs/ai.md`](../docs/ai.md): the AI interface, providers, routing, page access, hooks, and plugins that AI writes.
- [`docs/agent-panel-design.md`](../docs/agent-panel-design.md): the agent panel layout by state and its review cases.
- [`docs/agents.md`](../docs/agents.md): in-app API-key and CLI sessions, cross-provider model changes, private sessions, user skills, browser and file tools, mode-based approvals, outside-client grants, `arch-cli`, and `arch-mcp`.
- [`docs/hooks.md`](../docs/hooks.md): the hooks design (browser events, the shared hook scheduler, model tiers, the hook registry, JavaScript and shell hook scripts, bounded API-key and CLI agent runs, the guided editor, and the Tidy Tab Names preset are built): browser events, hooks that run scripts, agent runs with model tiers and record levels, the agent hook editor with the Tidy Tab Names preset, and events and hooks for outside programs.
- [`docs/live-sources.md`](../docs/live-sources.md): the live sources design, awaiting the user's approval: sidebar folders filled by a scheduled hook from feeds, GitHub searches, and granted addresses, and the reusable parts it adds to hooks.
- [`docs/site-rules.md`](../docs/site-rules.md): site rules (phase 1 built): matching, destination routing, Settings and menus, toast and Undo, storage, and sync; Production schema deployment and checks in the app are pending.
- [`docs/import-browsers.md`](../docs/import-browsers.md): browser import: formats read, mapping to Personas, spaces, and pinned tabs, permissions, and the import sheet.
- [`docs/onboarding.md`](../docs/onboarding.md): first-run onboarding: when it shows, its steps for the project, import, password extensions, and an agent, and the agent panel's setup suggestions.
- [`docs/web-store.md`](../docs/web-store.md): installing web extensions from the Web Store: package proof for `.crx` files, the client that downloads and stages store packages, the entry points, Chromium's store button, and updates (built), with the store's page addresses waiting for the user's step.
- [`docs/password-managers.md`](../docs/password-managers.md): the 1Password and iCloud Passwords plugins: finding native apps, the proof gate, installing Arch in `/Applications`, and the status in Settings (built), and the user's steps.
- [`docs/bookmarks.md`](../docs/bookmarks.md): the bookmarks design (saved pages, unloading, nested folders with their dragging, and the Bookmarks menu built): saved pages, unloading, nested folders, the Bookmarks menu, and the removed live folders.
- [`docs/updates.md`](../docs/updates.md): app updates through Sparkle from the repository's GitHub Releases: design, bundle signing, keys, release steps, notarization, and user steps.
- [`docs/localization.md`](../docs/localization.md): the interface's languages: string catalogs per module, Settings ▸ General ▸ Language, pages' `Accept-Language` on both engines, and how to add a string or a language.
- [`docs/device-templates.md`](../docs/device-templates.md): device simulation's template format, how the shipped iPhone and iPad values were measured, and the folder for device frames.
- [`docs/google-accounts.md`](../docs/google-accounts.md): keeping each Persona's Google account in Google links and switching it: address rules, the account list, and the address pill and Settings controls.

<a id="scripts"></a>

## 🛠️ Scripts

<!--
  README.md is a generated artifact.
  To change it, edit resources/README.preset.md and run ./scripts/readme_update.sh.
  Update the generator script when placeholders, paths, or section structure change.
-->

| Command | Description |
| :-- | :-- |
| `./scripts/setup_cef.sh` | Downloads the pinned CEF distribution, a release of the private `taeyoon0137/arch-chromium` repository, with the GitHub CLI into `Frameworks/cef` and copies its wrapper sources into the `CEFBridge` target. Run once per checkout and again after the pin changes. `ARCH_CEF_ARCHIVE` installs a local archive instead, to try an engine build before its release (see Getting started). |
| `./scripts/bundle_app.sh` | Assembles `build/Arch.app` from the build products and resource bundles, among them SwiftMath's math fonts, the CEF framework, the Sparkle framework for updates, the helper apps, `arch-cli` with its `arch-mcp` link, the app icon, the scripting definition, and the App Intents metadata, which it writes with Apple's metadata processor, and signs it. Sparkle's parts are signed from the inside out. It compiles the icon from `resources/assets/Arch.icon` with Xcode's asset compiler. With a provisioning profile that suits the signing identity, it embeds the profile and gives the app the iCloud and push entitlements the profile grants. |
| `./scripts/release_app.sh` | Creates a DMG with `Arch.app` and a link to `/Applications` in a laid-out window, using dmgbuild, codesigns it, signs it for Sparkle, and writes `appcast.xml` in `build/release/`. It notarizes and staples the app and DMG when `ARCH_NOTARY_PROFILE` names a `notarytool` profile. Only `--publish` uploads the DMG and appcast as the latest GitHub release, through `publish_release.sh`; otherwise it prints what it would upload. A dry run without a notary profile works offline (`docs/updates.md`). |
| `./scripts/changeset.py` | Manages changesets and the release notes (`docs/updates.md`, Changesets). `status` lists the pending changesets and the version they make; `release` writes them into the English and Korean notes of Arch Changes with their screenshots, under the release date and the next version (1.0.0 next, then minor for features and patch for fixes), sets `VERSION` in `bundle_app.sh`, and deletes them. `--dry-run` prints the notes. |
| `./scripts/publish_release.sh` | Publishes the DMG and appcast that `release_app.sh` made as the latest GitHub release, tagged `v<version>-<build>` on the build's commit. The release workflow runs it as its own step after notarization; `--dry-run` prints the command. |
| `./scripts/post_release_notice.py` | Saves the release notice, only the build number and version, in the public database of Arch's CloudKit container with a server-to-server key, so running copies check for the update right away. The Release notice workflow runs it after each successful release; without `CLOUDKIT_KEY_ID` and `CLOUDKIT_PRIVATE_KEY` it skips. `--dry-run` prints the request (`docs/updates.md`, Release notice). |
| `./scripts/set_release_secrets.sh` | Sets the repository secrets of the release pipeline with the GitHub CLI: the Developer ID identity from the Keychain with a random password, the Developer ID provisioning profile, the Sparkle key, the App Store Connect API key, and the engine token. It prints no value (`docs/updates.md`, Release pipeline). |
| `./scripts/check_page_reads.py` | Checks Chromium's visible text and editable-field exclusion on a local fixture page with a temporary profile. Run after assembling the debug bundle. |
| `./scripts/provision_app.sh` | Gets the development and Developer ID provisioning profiles for `xyz.taeyoon.arch` through Xcode's automatic signing of a stand-in project in a temporary folder, signed in with the Xcode account or an App Store Connect API key (`ARCH_ASC_KEY_ID`, `ARCH_ASC_ISSUER_ID`, `ARCH_ASC_KEY_PATH`), and reports each profile without the team. `--dry-run` prints the steps and the installed profiles. |
| `./scripts/install_app.sh` | Copies the signed `build/Arch.app` into `/Applications` as a real bundle for native apps, such as 1Password, that accept only browsers there. It refuses a bundle signed ad hoc or unsigned and replaces only an earlier Arch or a link. `ARCH_APP_SOURCE` and `ARCH_INSTALL_DIR` change the source and the destination folder. |
| `./scripts/dmg_background.sh` | Renders the DMG window's background, `resources/dmg/background.svg`, to `resources/dmg/background.tiff` at 1× and 2×. |
| `./scripts/verify.sh` | Runs the automated checks that apply to your working changes or, with `--since <base>`, to a branch: `scripts/test_git_guard.py` and `swift test`. It uses `scripts/check_changes.py` and reuses results when the inputs are unchanged (Choose checks by risk). |
| `python3 scripts/open_prs.py` | Checks one pull request or a stack before it opens: branch names, titles, bodies, branch order, changesets and commit authors. With `--open`, pushes the branches, opens the pull requests with the checked text and links a stack. |
| `./scripts/check_pr.sh` | Before a squash merge, checks one pull request or a stack up to and including the selected pull request. It runs `./scripts/verify.sh --since` with the base as the argument, uses `scripts/git_guard.py` to check the order and commit SHAs, then prints the checked revision. |
| `python3 scripts/git_guard.py push-rebased` | After a rebase onto `develop`, pushes the published work branch using an explicit lease on the saved remote SHA (Parallel branches). The push hook runs the same script. |
| `./scripts/readme_update.sh` | Regenerates `README.md` and `resources/readme-hero.svg` from `resources/README.preset.md` and `resources/readme-hero.preset.svg`. |

<a id="repository-structure"></a>

## 🗂️ Repository structure

```plaintext
arch-browser
├── .changeset/                     # Pending changesets, one plain note per user-facing change, used to create the text and screenshots for Arch Changes before a release
├── .claude/hooks/                  # Claude Code hook that refuses to open a pull request here without scripts/open_prs.py
├── .claude/skills/                 # The arch-pr skill for reviewing pull requests, the changeset skill for writing release notes, and the release skill
├── .github/                        # Pull request template and the release workflows: ranking the changesets, the release pipeline on each push to main, and the release notice after each release
├── .githooks/                      # Push hook that runs scripts/git_guard.py to protect branch history
├── Packages/
│   ├── ARCH/Sources/               # Feature modules: Agent, AgentControl, AI, Browsing, Controls, Events, Extensions, History, Hooks, Import, Onboarding, Plugins, Preferences, Sync, Terminal
│   ├── ARCH/Tests/                 # Tests: AgentTests, AITests, BrowsingTests, ExtensionsTests, HistoryTests, PluginsTests, SyncTests
│   ├── ARCHApp/Sources/            # App target, CEF helper executable, and arch-cli
│   ├── ARCHKit/Sources/
│   │   ├── ARCHEngine/             # Engine protocols, registry, and shared helpers
│   │   ├── ARCHEngineChromium/     # Chromium adapter using CEF
│   │   ├── ARCHEngineWebKit/       # WebKit adapter
│   │   ├── ARCHPrivateAPI/         # Private API registry and flags
│   │   └── CEFBridge/              # Objective-C++ bridge to the CEF C++ API
│   └── ARCHKit/Tests/              # ARCHEngineReadCheck for the manual page-read check and ARCHTestSupport for isolated test defaults
├── docs/                           # Design documents
├── resources/                      # README source, hero images, app icon, and DMG background
├── scripts/                        # Build, install, and README scripts (see Scripts)
├── .gitattributes                  # Line ending and attribute rules
├── .gitignore                      # Git exclusions
├── AGENTS.md                       # Agent working instructions (source of truth)
├── CLAUDE.md                       # Symbolic link to AGENTS.md
├── DESIGN.md                       # Native design system and interaction patterns
├── LICENSE                         # MIT License
├── Package.swift                   # Package manifest (maintained by hand)
└── README.md                       # Generated artifact
```
