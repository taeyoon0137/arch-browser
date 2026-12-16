---
name: changeset
description: Write the changeset for a user-facing change to Arch, the text, screenshots, and how-to guide that Arch Changes (the What's New page) shows after an update, in English and Korean. Use when a change adds or fixes something a user can notice, before its commit lands on develop, and when reviewing or rewriting files in .changeset/.
---

# Writing an Arch changeset

Every change a user can notice gets one file in `.changeset/`. At release, `scripts/changeset.py release` turns the pending files into the release's section of the English and Korean notes, `Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md` and `ko.lproj/WhatsNew.md`, which Arch shows as Arch Changes after the update (`docs/updates.md`, Changesets). Users read every word and look at every picture, so write and capture it as product content, not as a commit message.

## The file

Name it after the change in lowercase words joined by hyphens, such as `.changeset/keep-mac-awake.md`. One change per file.

A feature (`minor`, or `major` when the maintainer asks for one):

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

A fix (`patch`) is one paragraph per language, without a title, picture, or guide:

```markdown
---
bump: patch
---

## en

The sidebar's media card stays when you switch Persona or Space.

## ko

Persona나 Space를 바꿔도 사이드바의 미디어 카드가 그대로 남습니다.
```

- `bump: minor` adds something the user can use: a feature, a setting, a command, a new place to find something. `patch` fixes something that went wrong. `major` only when the maintainer asks for a major release. The first release after 0.x is 1.0.0 whatever the bumps say.
- A release's summary is one file of its own, such as `.changeset/release-summary.md`, with `kind: summary` and no bump in its front matter, and a list of at most three `- ` items in `## en` and `## ko`, each short enough for one line, that only shorten what the release's changesets say; `scripts/changeset.py` refuses more than three, and Arch Changes shows them under Summary on a callout under the version's number, and a version without one shows no box.
- Internal work a user cannot notice (refactors, tests, scripts, documentation) gets no changeset.
- Both `## en` and `## ko` are required, and they say the same thing.
- A feature's title never repeats the page's own name, Arch Changes, or the version heading above it; each version already shows under its own number. The script refuses a feature without a `###` title in either language.

## The text

1. Say what changed for the user, from their side of the screen: what they can now do, see, or stop worrying about. Not how it was built.
2. Title: the feature's name or what it lets the user do, in title case in English, at most about six words.
3. Paragraphs: one or two, each at most about 40 words, in the present tense. Start with the change, not with "Added", "Fixed", or "Now". Say what it is for, not only what it is.
4. A fix describes the corrected behavior, not the bug's mechanism: "Picture in picture starts only when you leave the page, not when Arch loses focus."
5. No internal names: no types, files, modules, flags, keys, branch or task names, engine internals, or Arch's code words. Say "Chromium pages", not "CEF".
6. No commit voice: no "Fix:", "Feat:", ticket IDs, "we", or apologies. No exclamation marks or marketing words ("blazing", "seamless", "powerful").
7. Never name another browser product. Browser import may say "another browser".
8. Do not promise what the build does not do, and leave out a change that a later changeset in the same release undoes.

## The how-to guide

Every feature has one to three `> ` lines that tell the user how to start using it:

- Where to find or turn it on, with the interface's own names and ▸ between levels, such as Settings ▸ AI ▸ Agent Tasks, View ▸ Developer ▸ Show Developer Tools, or ⌥⌘I.
- What to do first, in the imperative: "Choose", "Press", "Turn off".
- Check every name against the string catalogs (`Resources/Localizable.xcstrings` of the owning module) in both languages. The Korean guide uses the Korean interface's names, such as 설정 ▸ AI ▸ 에이전트 작업.

## English and Korean

- English: plain, direct product English, as the interface writes it. "You" for the user is fine; avoid "we".
- Korean: natural Korean in 합니다체, written for Korean readers rather than translated word for word. Keep Persona, Space, Arch, Chromium, and WebKit in English; never 페르소나 or 스페이스. Put Korean names in quotation marks (‘ ’) only when quoting a control's label in a sentence. Use only Hangul, Latin letters, digits, and symbols, never Chinese characters or kana.
- Read the two side by side: the same facts, the same guide steps, nothing added in one language.

## Screenshots

A feature with something to see gets a pair of screenshots named in its front matter as `image: <name>`, stored as `.changeset/images/<name>-light.png` and `<name>-dark.png`. Korean-interface screenshots, when the picture shows interface text, go beside them as `<name>-ko-light.png` and `<name>-ko-dark.png`; the Korean notes show those, and the English ones otherwise. Fixes get no pictures.

- Capture from an isolated review app built from the change, never from the user's own Arch. Stamp its binary with the current SDK (`xcrun vtool -set-build-version macos <min> "$(xcrun --sdk macosx --show-sdk-version)" -replace`, then re-sign, as `scripts/bundle_app.sh` does) and check `otool -l` shows it, or the window draws the old design.
- The review app runs with a temporary home (`CFFIXED_USER_HOME`), its own bundle identifier, no keychain prompts, no activation, and no real input, on a display the user is not working on. Open what the picture needs through the app's own menus by accessibility actions or a prepared session file.
- Each picture is product content that could stand as a marketing image: a real scene of Arch in use, not a developer's test window. Capture it from the running app; never draw, mock up, or retouch a screen.
- Set the scene as someone would use Arch. Show real public web pages that need no account, such as Arch's repository on GitHub (`https://github.com/taeyoon0137/arch-browser`) or Apple's home page (`https://www.apple.com/`), never a page made for the picture, and never sign in. Set the sidebar up as one used for a long time, so the sidebar holds no empty placeholders: several pinned tabs in the top grid, favorite tabs in the Space's list with a folder of two or three tabs and a collapsed folder, and open tabs with a folder, all of such pages with their own titles and icons, in a Persona and Space named "Personal" (Korean: "개인"; folder names in the interface's language). Pick pages that show no account, personal data, sign-in prompt, banner, or console error. Show nothing that reads as a test: no "test", "probe", or "check" in names, no first-run notices or tips, and no scroll bars (pass `-AppleShowScrollBars WhenScrolling`).
- Never show another browser's name, including Chromium's own notices that name its product, such as the developer tools' language bar. Turn such notices off in the review profile before capturing, as the developer tools' `disable-locale-info-bar` preference does.
- Show nothing of a person: no accounts, names, history, messages, or file paths of a real user. Check every pixel for personal data before saving.
- Each picture shows a part of Arch's window, enlarged, on a translucent gray backdrop, as the user would see the window on their desktop: capture the window with its shadow (`screencapture -l <window>`), then crop a rectangle that leaves backdrop beyond the window's edges on one or two sides, such as its top and leading edges, and lets the window run past the picture's other edges. The window's own corner, edge, and shadow show that it is a window, and the picture reads as a close look at part of it, not as a loose control. Never crop flush to a control or group. Do not use a macOS desktop picture unless Apple's terms that allow it are checked first.
  - The backdrop is black at 5% in the light pictures and white at 7% in the dark ones, so the notes' surface shows through.
  - Crop to the feature and its context, such as the page and its developer tools under the window's toolbar, or a setting's group in the Settings window beside its sidebar, about 700 to 800 points of the window across, so its text reads at the notes' width.
- Size each picture for the notes column, about 600 points wide, and check it there: open Arch Changes in the review app with the notes built from the changesets and confirm the picture's interface text reads at that width.
  - Use the same window size and crop for every appearance and language, then scale each file to 1200 pixels wide.
- When a picture shows a page, a logo, or another asset that someone else owns, such as GitHub's or Apple's, credit it with a `^ ` line under the picture's place in each language, as in `^ The GitHub interface in the picture belongs to GitHub, Inc.` and `^ 그림 속 GitHub 화면은 GitHub, Inc.의 자산입니다.` Arch Changes shows it in small text under the picture.
- Capture a Korean pair whenever the picture shows interface text, from the Korean interface with the same scene.
- Look at every image at full size before committing it: the feature is in view and large enough to read, nothing is cut off or overlapping, nothing personal or test-like shows, no other browser is named, and the light, dark, and Korean images match.

## Check before committing

- Read every sentence as a user who never saw the code. Would they know what to try or what no longer happens?
- Run `scripts/changeset.py status` to see every pending change and the version they make, and `scripts/changeset.py release --dry-run` to read both languages' notes as the page will show them. No two entries say the same thing.
