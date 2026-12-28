# Writing and reviewing an entry

Read for an actual entry. Skip for internal work.

## The reader

The reader already uses Arch, has just updated and sees these notes once. A new profile does not get the page, and setup is behind everyone who does. Before writing, ask what this person will see or do differently from today, and write only that.

- Lead with what they will notice first or need to act on.
- Leave out instructions for a screen they are already past, such as how to skip the introduction. Give a change to first launch or setup one line at most.
- Leave out what changes nothing for someone using the app, such as link preview images for the website.
- Reread the finished entry as this person. Cut every sentence they could skip without missing anything.

## Voice

The notes announce the release to the people who use Arch. Write each line as news about what this release brings them. Avoid general descriptions of what Arch can do. Name the feature and say whether it was added, was redesigned, or now works differently. Use the same voice in the summary and the body.

Write in the voice of 이태윤, who builds Arch for his own use. When the need is known, show what got in the way and what got easier. Let that perspective come through without a recurring introduction or invented anecdotes. Leave feedback invitations to Arch Changes, which adds one to the latest version at display time.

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
4. For a fix, describe the corrected behavior, where to find it if relevant, and omit the cause of the bug. For example, "Picture in picture starts only when you leave the page, not when Arch loses focus."
5. Omit internal names for types, files, modules, flags, keys, branches, and tasks. Leave out engine internals and Arch's code words. Say "Chromium pages" instead of "CEF".
6. Avoid commit language. Leave out "Fix:", "Feat:", ticket IDs, "we", and apologies. Do not use exclamation marks or marketing words such as "blazing", "seamless", or "powerful".
7. Never name another browser product. For browser import, you may say "another browser".
8. Promise only what the build does. Omit any change that a later changeset in the same release reverses.

## The how-to guide

A guide is optional. Add one to three `> ` lines only when the reader must turn the feature on or could not find it from the text. Write none for a change that applies by itself, such as a new icon, or for a screen they are already past.

- Show where to find or enable the feature. Use the names shown in the interface and separate levels with ▸, as in Settings ▸ AI ▸ Agent Tasks, View ▸ Developer ▸ Show Developer Tools, or ⌥⌘I.
- Tell users what to do first. Use imperative verbs such as "Choose", "Press", or "Turn off".
- Check every name in both languages against the owning module's string catalogs (`Resources/Localizable.xcstrings`). Use the Korean interface labels in the Korean guide, as in 설정 ▸ AI ▸ 에이전트 작업.

## English and Korean

- Write in the same plain, direct English as the interface. You may address the user as "you". Avoid "we".
- Write natural Korean in 합니다체 for Korean readers. Avoid word-for-word translations. Keep Persona, Space, Arch, Chromium, and WebKit in English. Never use 페르소나 or 스페이스. Put Korean names in quotation marks (‘ ’) only when quoting a control's label in a sentence. Use only Hangul, Latin letters, digits, and symbols. Never use Chinese characters or kana.
- Read both versions side by side. Check that they give the same facts and guide steps, with nothing extra in either language.
