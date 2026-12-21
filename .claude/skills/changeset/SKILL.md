---
name: changeset
description: Write Arch's release notes in English and Korean, including the changesets, screenshots, how-to guides, and summary that Arch Changes (the What's New page) shows after an update. Before a release, the changesets are only ranked and summarized (the release skill, .claude/skills/release/SKILL.md). Also use this skill when reviewing or rewriting files in .changeset/.
---

# Writing an Arch changeset

Arch's release notes begin with changesets in `.changeset/`. For each user-facing change, the agent making it writes one complete changeset using a template from `.changeset/templates/`. Before a release, they are only ranked and given a summary, following the release skill (`.claude/skills/release/SKILL.md`). At release time, `scripts/changeset.py release` uses the pending files to add a new section to both the English notes (`Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md`) and the Korean notes (`ko.lproj/WhatsNew.md`). After the update, Arch displays the notes in Arch Changes (`docs/updates.md`, Changesets). The notes are public. Use every word and screenshot to introduce the change to users. Avoid the style of a commit message.

## With each change: the changeset

For each user-facing change you make, add one changeset on the same branch so both reach `develop` in the same pull request. A `Feat` or `Fix` pull request adds a changeset other than `.changeset/README.md`. `scripts/open_prs.py` checks only that such a pull request adds a `.md` file in `.changeset/`. Only the pull request review can check that every user-visible change is covered (`.claude/skills/arch-pr/SKILL.md`).

- Choose `.changeset/templates/feature.md` for a feature or `.changeset/templates/fix.md` for a fix. Copy the template into `.changeset/`. Name the copy after the change, using lowercase words separated by hyphens, as in `.changeset/keep-mac-awake.md`. Leave out the rank number.
- In the front matter, use `bump: minor` for something new or `bump: patch` for a fix.
- For a feature, write the full note in both `## en` and `## ko`. Include a `### ` title, one or two paragraphs, and a how-to guide in each section. Add a credit line in each language if the screenshots show someone else's page or asset. Decide whether an image helps the user understand the change, and keep the reason (see Screenshots). Follow the guidance below for the text, guide, translations, and screenshots.
- For a fix, write one or two plain sentences in each language. Explain what changed for users and where to find it, if relevant. Use the names shown in the interface. Omit the title, screenshot, and guide.
- Describe what the build does and check your description against the code.

## The file

Use one file per change. Before a release, `scripts/release_notes.py apply` begins each filename with the entry's two-digit rank, as in `.changeset/03-keep-mac-awake.md`, and writes the summary as `00-summary.md`. The script `scripts/changeset.py` processes files in filename order, with features before fixes.

A feature uses `minor`, or `major` when the maintainer requests a major release.

```markdown
---
bump: minor
image: keep-mac-awake
---

## en

### Keep the Mac Awake While Agents Work

While an agent works, the Mac no longer goes to sleep on its own, so a long task keeps running. The display can still turn off. It is on by default.

> Turn it off in Settings ▸ AI ▸ Agent Tasks with Keep Mac Awake While Agents Work.

## ko

### 에이전트가 작업하는 동안 Mac 깨워 두기

에이전트가 작업하는 동안에는 Mac이 스스로 잠자기에 들지 않아, 오래 걸리는 작업도 끊기지 않고 이어집니다. 화면은 그대로 꺼질 수 있습니다. 처음부터 켜져 있습니다.

> 설정 ▸ AI ▸ 에이전트 작업에서 ‘에이전트가 작업하는 동안 Mac 잠자기 방지’를 끄면 됩니다.
```

For a fix (`patch`), write one or two sentences in each language. Omit the title, screenshot, and guide.

```markdown
---
bump: patch
---

## en

The sidebar's media card stays when you switch Persona or Space.

## ko

Persona나 Space를 바꿔도 사이드바의 미디어 카드가 그대로 남습니다.
```

- Use `bump: minor` when users gain a feature, a setting, a command, or a new place to find something. Use `patch` for fixes and `major` only when the maintainer requests a major release. The first release after 0.x is 1.0.0 regardless of the bumps.
- Give the release summary its own file, `.changeset/00-summary.md`. Include `kind: summary` in the front matter and omit the bump. In each of `## en` and `## ko`, write at most three `- ` items, each short enough to fit on one line. Summarize only what the release's changesets say. Arch Changes displays the list under Summary in a callout below the version number. Versions without a summary have no callout.
- Omit changesets for internal work users cannot notice, such as refactors, tests, scripts, and documentation. You may include a changeset for a significant performance improvement.
- Include both `## en` and `## ko`. They must say the same thing.
- Never repeat the page name, Arch Changes, or the version heading in a feature title. Each version already appears under its own number. The script rejects a feature if either language lacks a `###` title.

## Voice

The notes announce the release to the people who use Arch. Write each line as news about what this release brings them. Avoid general descriptions of what Arch can do. Name the feature and say whether it was added, was redesigned, or now works differently. Use the same voice in the summary and the body.

Here are the maintainer's examples for the summary.

| Instead of | Write |
| --- | --- |
| 업데이트 후 달라진 점과 새 기능 사용법을 확인할 수 있습니다. | 이제 Arch를 업데이트하면 무엇이 달라졌는지 소개해 드립니다. |
| 화면이 꺼져도 에이전트가 긴 작업을 이어 갑니다. | 화면이 꺼져도 에이전트가 긴 작업을 이어 가도록 잠자기 방지 기능이 추가되었습니다. |
| Chromium 개발자 도구에서 페이지를 3D로 살펴볼 수 있습니다. | Chromium 개발자 도구가 리뉴얼되었습니다. 새 디자인과 3D 도구 등이 추가되었습니다. |

Use the same voice in English. "Arch now introduces what changed after each update.", "Developer tools for Chromium pages are redesigned, with a new design and a 3D View."

## The text

1. Write from the user's perspective. Explain what they can now do, see, or stop worrying about. Leave out implementation details.
2. Use the feature's name or what it lets users do as the title, in title case in English. About six words or fewer is recommended, but a title need not be forced to fit.
3. Write one or two paragraphs. Announce the change as news from Arch to the user. Name the new or changed feature and say whether it was added, was redesigned, or now works differently. Then describe what it lets the user do. Explain what the feature is for.
4. For a fix, describe the corrected behavior and omit the cause of the bug. For example, "Picture in picture starts only when you leave the page, not when Arch loses focus."
5. Omit internal names for types, files, modules, flags, keys, branches, and tasks. Leave out engine internals and Arch's code words. Say "Chromium pages" instead of "CEF".
6. Avoid commit language. Leave out "Fix:", "Feat:", ticket IDs, "we", and apologies. Do not use exclamation marks or marketing words such as "blazing", "seamless", or "powerful".
7. Never name another browser product. For browser import, you may say "another browser".
8. Promise only what the build does. Omit any change that a later changeset in the same release reverses.

## The how-to guide

Give every feature one to three `> ` lines explaining how to start using it.

- Show where to find or enable the feature. Use the names shown in the interface and separate levels with ▸, as in Settings ▸ AI ▸ Agent Tasks, View ▸ Developer ▸ Show Developer Tools, or ⌥⌘I.
- Tell users what to do first. Use imperative verbs such as "Choose", "Press", or "Turn off".
- Check every name in both languages against the owning module's string catalogs (`Resources/Localizable.xcstrings`). Use the Korean interface labels in the Korean guide, as in 설정 ▸ AI ▸ 에이전트 작업.

## English and Korean

- Write in the same plain, direct English as the interface. You may address the user as "you". Avoid "we".
- Write natural Korean in 합니다체 for Korean readers. Avoid word-for-word translations. Keep Persona, Space, Arch, Chromium, and WebKit in English. Never use 페르소나 or 스페이스. Put Korean names in quotation marks (‘ ’) only when quoting a control's label in a sentence. Use only Hangul, Latin letters, digits, and symbols. Never use Chinese characters or kana.
- Read both versions side by side. Check that they give the same facts and guide steps, with nothing extra in either language.

## Screenshots

Choose an image when the change matters to users and seeing it helps them recognize or use it. Show the experience itself. For example, illustrate update announcements with Arch Changes open and a running agent with the agents card expanded at the top right. Put the path to the setting in the guide. A minor addition such as a list of licenses can use text alone.

Make this decision for every feature and state its reason, also when the answer is text alone. A feature with no image and no stated reason is an omission, not a decision. The criterion above is unchanged: recording the decision does not make any feature need a screenshot.

For illustrated features, name the screenshot pair in the front matter with `image: <name>`. Save the pair as `.changeset/images/<name>-light.png` and `<name>-dark.png`. If the screenshots show interface text, save a Korean pair alongside them as `<name>-ko-light.png` and `<name>-ko-dark.png`. The Korean notes use the Korean pair when available and the English pair otherwise. Do not include screenshots for fixes.

- Build an isolated review app from the change and use it to capture screenshots as you write the feature's changeset. Never use the user's own Arch. Stamp the binary with the current SDK by running `xcrun vtool -set-build-version macos <min> "$(xcrun --sdk macosx --show-sdk-version)" -replace` and then re-signing it, as `scripts/bundle_app.sh` does. Verify that `otool -l` shows the current SDK. Without the stamp, the window uses the old design.
- Run the review app on a display the user is not working on. The `lldb` session keeps the app from activating. Never let the session continue until its breakpoints are set. Never detach or pause it while the app is running. Use a temporary home (`CFFIXED_USER_HOME`) and a separate bundle identifier. Do not trigger keychain prompts, activate the app, or use real input. To open what you need for the screenshot, use accessibility actions on the app's own menus or a prepared session file.
  - From the repository root, import `review_process` from `scripts.review_app` in the capture harness. Use `with review_process(executable, *args, home=home, lldb=True, stdin=subprocess.PIPE, text=True) as debugger:` for the whole capture. Pass the review executable and its arguments, including any existing `--disable-features=...`. The launcher sets the mock keychain and disables Chromium's update clone. Do not overwrite `target.run-args` or pass replacement arguments to `process launch`.
  - Before launch, set `CFFIXED_USER_HOME` to the same temporary home in `target.env-vars` and set breakpoints that keep the app quiet. On `SecItemCopyMatching` and `SecItemAdd`, call `SecKeychainSetUserInteractionAllowed(0)` and continue. On `-[NSApplication activateIgnoringOtherApps:]`, `-[NSApplication activate]`, and `-[NSRunningApplication activateWithOptions:]`, return at once without activating.
  - Capture compatible scenes in one run. Use the review app's Quit menu, wait for the app to exit, then quit LLDB and wait for it inside the block. Check for leftover clones as described in [AGENTS.md](../../../AGENTS.md#protect-data-and-project-boundaries) before repeating a capture. Keep the requested evidence and remove disposable bundles and profiles.
  - Never set `ARCH_NO_LOGIN_KEYCHAIN`: it marks a test process, and `LoginKeychainGuard` stops the app on purpose when anything reaches the login keychain.
- Each screenshot should be good enough to use in marketing. Show Arch in real use and avoid developer test windows. Capture the running app. Never draw, mock up, or retouch a screen.
- Choose an attractive public page that someone would ordinarily visit for this task. Verify it demonstrates the feature. For default typography, check that the page actually uses the browser’s default font. Never use a page made for the screenshot or sign in. Visit tabs in the review session so the visible sidebar includes loaded tabs. An expanded folder full of inactive tabs makes the scene look staged. Pin several tabs in the top grid. In the Space's list, include favorite tabs with a folder of two or three tabs and a collapsed folder. Include open tabs with a folder too. Use public pages with their own titles and icons for all these tabs. Name both the Persona and the Space "Personal" ("개인" in Korean). Name folders in the interface language. Choose pages that show no account, personal data, sign-in prompt, banner, or console error. Leave no sign of testing. Keep "test", "probe", and "check" out of names. Hide first-run notices, tips, and scroll bars (pass `-AppleShowScrollBars WhenScrolling`).
- For extensions, use verified icons from the actual products, with the user's approval. If artwork is missing, ask before substituting anything. Never draw stand-ins.
- Never show another browser's name. This includes Chromium notices that name its product, such as the developer tools' language bar. Disable these notices in the review profile before capturing, as the developer tools' `disable-locale-info-bar` preference does.
- Show no personal information, including a real user's accounts, names, history, messages, or file paths. Check every pixel for personal data before saving.
- If a screenshot shows a page, logo, or other asset owned by someone else, such as GitHub or Apple, credit the owner in both languages. Place a `^ ` line below the screenshot's position in each language, as in `^ The GitHub interface in the picture belongs to GitHub, Inc.` and `^ 그림 속 GitHub 화면은 GitHub, Inc.의 자산입니다.` Arch Changes displays the credit in small text below the screenshot.
- Whenever a screenshot shows interface text, capture a Korean pair using the Korean interface and the same scene.

### Frame the scene

Start with a window at a realistic working size. Open the feature in the state the note describes. Pick the closest framing below and check a first capture at the width of the notes column, about 600 pt. Adjust the live scene and capture bounds until the subject is clear. Keep the actual page in its normal desktop layout.

| Scene | Starting point | What to adjust |
| --- | --- | --- |
| Browser window with both sides visible | Use a 1560 × 950 pt window at 2×. Include 70 pt of backdrop above and on either side of the window. Export a 1200 × 680 px PNG. | Keep the top and both sides aligned across entries. Let the bottom continue beyond the image. For Flags and Arch Changes, keep the whole page width in view and show enough of the list or timeline to convey its structure. |
| Docked developer tools | Use the same browser framing. Dock on the right and open the feature being announced, such as 3D View. | Adjust the divider so the desktop page and the tool are both useful. Check that the visualization has loaded, its controls are visible and the page still has room. |
| Popover or card | Keep the parent window at a normal working size. Frame the open control with its anchor, nearby context and the native window shadow. | Move the capture bounds toward the subject. For Site Settings, keep the top and left edges and limit the space below the popover. For the upper-right agents card, keep the top and right edges and let the left and bottom extend out of frame. |
| Small window shown in full | Center the whole window with its shadow and space on all sides. | Include its sidebar and surrounding controls when they help locate the feature. |

- Measure the backdrop from the window frame, excluding its shadow. Capture the native shadow. Use black at 5% opacity for the light backdrop and white at 7% for dark so the notes’ surface shows through.
- For a close-up, narrow the captured area so the subject grows at the final display width. Trimming height alone leaves its scale unchanged. Keep the subject intact and adjust only the edges the user addressed. Preserve intentional cropping elsewhere.
- Once the framing works, reuse the same window size, content state, scale, margins and output dimensions for all languages and appearances of that scene. Export at 1200 px wide. Close-ups can have their own aspect ratio.
- Compare related scenes side by side at the same display width. For browser windows, check the size and position of the window buttons, sidebar and page edge. If they differ, correct the capture before export. Check the result in Arch Changes with the notes loaded.
- Before committing, inspect every image at full size. Check that the feature is visible and large enough to read, the subject is unobstructed and each edge matches the requested framing, nothing looks personal or test-related, no other browser is named, and the light, dark, and Korean images match.

## Show the user the finished changeset

After writing or revising a changeset, show the user the complete English and Korean text together, including the guide and credits. For a change without a screenshot, show the text alone.

For an illustrated entry, show every actual image that will ship with it, including reused images. Group images by feature, label each one by language and appearance, and give each a number. Make the full-size originals accessible. A single example cannot stand in for the other variants. If a preview fails to display, fix the delivery before requesting a decision.

Ask the user to review the presented material. Wait for explicit approval before publishing it in a PR or merging it. Track which versions the user reviewed. After a revision, show the affected entry and its images again. Keep approval for unchanged entries. If feedback is unclear, ask which image and detail the user means before changing an image or adding a design rule. Keep the review conversation out of public notes.

## Check before committing

- Read every sentence as a user who has never seen the code. Would they know what to try or what no longer happens?
- Run `scripts/changeset.py status` to see all pending changes and the resulting version. Run `scripts/changeset.py release --dry-run` to read the notes in both languages as they will appear on the page. Check that no two entries say the same thing.

## Record the evidence

Opening, merging and releasing each need a complete private review checklist, built from the actual commits and changesets (`AGENTS.md`, Account for every item in a review checklist). Prepare it with the command named there and take file names and fields from its output. Keep it out of the repository and the pull request. Its rows are generated: fill them, and never add or remove one. For each changeset they ask for what this skill already has you decide:

- The screenshot decision and its reason, for every feature.
- Each behavior the note promises, as its own observation inside the row's `evidence`, with its kind of evidence as `AGENTS.md` names the kinds. A note that covers two engines, several states or several steps of the guide promises several behaviors. One observation does not stand for the others.
- Both languages: `## en` and `## ko` read side by side, with the interface names checked against the string catalogs.
- Every image that ships with the entry, by variant: light, dark, and the Korean pair when there is one. Each was inspected at full size, or the row stays `pending` and says which was not.
- The user's approval, with the versions of the text and images they saw. It goes in the private approval row only, never in the notes or the pull request.

The checklist records decisions and honest evidence. It makes no screenshot, test or check by hand mandatory. A row that does not apply is `pass` with the reason in `evidence`. A row you could not do stays `pending`, says what is missing, and goes to the user.

## Before a release: order and summary

Before a release, the pending changesets are ranked and summarized, and nothing else. Entries are not merged, dropped, or rewritten at this step: each one is already complete.

1. Rank the changesets by how much they benefit users or how strongly users will feel their effects, features before fixes and plain bug fixes last.
2. Write a summary of the release that users can understand at a glance: one to three single-line items in each language, following the Voice section, and saying only what the changesets say.

`scripts/release_notes.py` holds the prompt for both steps and checks the model's JSON answer as data before applying it: the order names each pending changeset once, and the summary has one to three single-line items in both languages. The default path is the Release notes workflow, which the maintainer starts in GitHub Actions; it also writes the notes with `scripts/changeset.py release` and opens the one pull request to `develop` that holds them (`.claude/skills/release/SKILL.md`). The local path runs the same prompt through `codex exec` (`scripts/release_notes.py codex`), also when the maintainer asks for a correction in their own words (`--request`), and `scripts/release_notes.py apply` applies its answer. See `docs/updates.md`, Changesets.
