<!--
Arch's release notes, which Arch Changes shows (Help ▸ Arch Changes, whats-new://; docs/updates.md, What's New and Changesets). WhatsNew.md is English; ko.lproj/WhatsNew.md is Korean.
scripts/changeset.py release writes them from .changeset/ before each release: a "## yyyy. m. d." heading for each release date and, under it, a "### x.y.z" heading for each version released that day, the newest first. Under a version, up to three "* " lines that sum it up come first; each feature is a "#### " title, an optional "![title](name)" screenshot (WhatsNew-<name>-light.png and -dark.png beside this file) with an optional "^ " line under it that credits what it shows, its paragraphs, and "> " lines on how to use it; the version's fixes follow as "- " lines.
Arch opens the page once after an update whose newest version the user has not seen. Edit a released entry here if it needs it; add new changes as changesets. Comments like this one never show.
-->

## 2026. 12. 23.

### 1.2.0

* Arch Changes now lets you open a GitHub Issue or chat with an agent to shape feature ideas.
* Developer Tools now adds device previews for iPhone and iPad layouts, including iPhone Duo.
* The address bar now searches Arch, plugin, and developer tools commands, and some devtools menus now use macOS native menus.

#### Feature Requests

You can now open a GitHub Issue from Arch Changes, or talk with an agent to shape your idea into a suggestion.

> Choose Help ▸ Arch Changes and scroll to the end of the latest version.

#### Device Preview in Developer Tools

![Device Preview in Developer Tools](device-preview)

^ The Swift.org screen and the Swift logo belong to the Swift project and Apple Inc. Other logos belong to their respective owners. The iPhone frame is from Apple’s Simulator.

Booting Simulator for a line break was a bit much. Now you can preview iPhone and iPad layouts in each tab, including iPhone Duo folded, unfolded or on either half.

The built-in browser uses WebKit. To work around limitations in macOS WebKit, Arch uses Chromium for the full preview and closely matches the device UI. Check layouts in Arch and WebKit behavior on a device or in Simulator.

> Press ⌥⌘I to open Developer Tools, then choose View ▸ Developer ▸ Device Preview.
> To add your own frame in Chromium, choose Device Frame ▸ Show Frames Folder. Use the filename shown in the menu.

#### Arch Commands in the Address Bar

![Arch Commands in the Address Bar](arch-commands)

^ The Swift.org page in the picture belongs to the Swift.org contributors. The Apple and Apple Developer favorites visible in the picture belong to Apple Inc., and the Wikipedia favorite belongs to the Wikimedia Foundation.

Type > in the address bar and it turns into a chevron, so what follows searches commands. The list shows Arch's commands, plugin commands and, on Chromium pages, developer tools commands, even while the tools are closed. A badge on each row shows where the command comes from. A command that needs a panel opens the developer tools. Capture Viewport does not.

> Press ⌘L and type >screenshot.
> Choose a command from the list.

#### Native Menus in Developer Tools

Chromium developer tools now open macOS menus in some places, such as the right-click menu of a panel tab, so they look like the other menus in Arch.

> Open Chromium developer tools and right-click a panel tab.

## 2026. 12. 21.


### 1.1.1

* Arch Changes now shows screenshots for version 1.1.0.

- Arch Changes now shows screenshots under version 1.1.0.

### 1.1.0

* Arch now lets you attach files anywhere on the Agent Panel and show previews.
* Arch now shows outside programs in the Agent Panel and lets you order AI connections.
* Chromium pages and developer tools now match macOS better, and developer tools can take screenshots.

#### Attach Files Anywhere on the Agent Panel

![Attach Files Anywhere on the Agent Panel](panel-attachments)

^ Website from Swift.org contributors.

Files, folders, links, text and pictures can now be dropped anywhere on the agent panel, not only on its message field, and the panel shows a ring while a drop can land. Files you attach, with Attach, by dropping or by pasting, show as previews above the message field instead of as file paths in its text: a picture shows its thumbnail, and any other file its icon, name and size, each with a button to remove it. Your sent messages show the same previews, also in sessions you reopen.

While a task runs, a new thought, a step such as running a command, or a note now fades in as it slides into place instead of appearing at once. With Reduce Motion on, it only fades in.

> Drag files from Finder onto the agent panel.

#### Outside Programs in the Agent Panel

![Outside Programs in the Agent Panel](outside-programs)

^ Website from Swift.org contributors.

Programs that use Arch from outside, such as `arch-cli`, now show in the agent panel like Arch's own agent tasks. The panel's list of tasks shows each connected program, with a spinner while it works and a dot while it waits for you, and a program's steps open in the panel beside that list. A request it waits on stays pinned below its steps, as for a task. Tasks a program starts with `arch-cli task` are in the list too. The indicator at the top right of the page shows only while a program is working or waiting, not just because it is connected, and the browser sidebar no longer lists connected programs above the Persona's name.

> Open the agent panel's list of tasks to see the programs connected to Arch.

#### Order and Name Your AI Connections

![Order and Name Your AI Connections](ai-connections)

Saved connections can now be put in the order you want. The model menus list them in that order, and while a feature has no model of its own, it uses the first connection that has one. A Claude Code or Codex connection also shows its alias on the first step, so two connections of one service are easy to tell apart.

> Choose Move Up or Move Down beside a connection in Settings ▸ AI ▸ Connections.
> Choose Edit… and type an alias under Find the Tool.

#### Form Controls That Match macOS

![Form Controls That Match macOS](macos-controls)

^ Google Advanced Search from Google. Sidebar icons from Apple, Swift.org and WebKit.org.

Buttons, text fields, menus, checkboxes, sliders, date fields and the other controls on Chromium pages are redesigned to follow the look they have on WebKit pages, in light and dark, so a form looks much the same on either engine. A site's own styling still comes first.

> To see a site with the engine's original controls and font, turn on Compatibility Mode in Site Settings in the address bar.

#### Screenshots from the Developer Tools

![Screenshots from the Developer Tools](devtools-capture)

^ Website from Swift.org contributors. Sidebar icons from Apple, Swift.org and WebKit.org.

The Chromium developer tools can now take screenshots: what you see, the full page, one element or an area you draw. Each picture is saved as a download, following your download settings.

> Press ⇧⌘P in the developer tools, type “screenshot” and choose a command.
> For one element, right-click it in Elements and choose Capture node screenshot.

#### Controls That Respond to a Press

Buttons, rows, and tiles across Arch now shrink a little while pressed and spring back when released, so you can feel each click land. With Reduce Motion on, they keep their size.

Settings look lighter too. Its buttons and dividing lines are softer, and a folded section opens from anywhere on its title row, with room between the rows inside. The line between pinned and open tabs in the sidebar is lighter as well.

> Turn on Reduce Motion in System Settings ▸ Accessibility ▸ Motion to keep them still.

- Outside programs now follow their access level when they open a page in one of your tabs, and only you can allow the AI providers a hook sends to, with Review ▸ Allow. Agent cards for copying to the clipboard, printing and showing an Arch page appear in your language, and AI settings saved by a newer Arch are kept in a copy before an older Arch saves over them.
- In the Chromium developer tools, the tab bar's overflow button and right-clicks open their menus again, and the menus match the rest of Arch. Checkboxes keep their checkmark under the pointer, toolbar buttons that are on look like Arch's own, more icons are SF Symbols, and the 3D View and Arch's own buttons follow the tools' Language setting.
- Open Chromium developer tools now follow a change of the Space tint or the system accent color right away, in their own window too. In a private window, the tools' own window is dark like the window itself.
- Questions from the Chromium developer tools now appear on an Arch card named Developer Tools, in the window that shows the tools. Their file panels open in the same window, and viewing a site’s certificate opens the macOS certificate sheet.
- The Chromium developer tools can now work with a folder on your Mac for workspaces and overrides. Arch shows the folder’s full path and asks before the tools read or change its files.
- Developer tools shortcuts such as F8 now work while the Chromium page has the focus, as long as neither the page nor Arch uses them. Right-clicking a text field in the tools opens the editing menu.
- Picking a color from the screen works on Chromium pages and in the developer tools, with the macOS color sampler.
- When a new download has finished, the library button now opens the library on Downloads.
- An update that was ready when you quit Arch is now applied the next time Arch opens, even when its installation had not finished. If it can't be applied, Arch opens in its current version.
- When you have many tabs open, holding Command to see tab numbers, switching tabs, and closing a tab are faster.
- The site settings in the address bar take less room: the popover and its tiles, rows, and extension icons are four fifths of their former size.
- A site with Compatibility Mode on now keeps the engine's own font when its tab opens straight onto the site or reopens after Arch restarts.
- Long replies now appear more smoothly in the agent panel as the agent writes.

## 2026. 12. 18.

### 1.0.1

* Pinned tabs and tab rows now show playback indicators again without blinking during calls.
* Sidebar Space swipes now move open tabs along with the rest.
* Closing a sidebar media card now also pauses playback, and its AirPlay button sits beside Close.

- Pinned Tabs show sound bars again and tab rows show notes, without blinking during calls.
- Swiping between Spaces in the sidebar now moves the open tabs together with the rest.
- Closing a sidebar media card now also pauses its media.
- The media card's AirPlay button now sits beside its close button.
- The find bar's close button stays in view after you type a search.

## 2026. 12. 17.

### 1.0.0

* Site Settings now brings full-page capture and Space selection together.
* After updates, Arch Changes now shows what’s new and how to use it.
* A new setting keeps your Mac awake while agents work.

#### Redesigned Site Settings Popover

![Redesigned Site Settings Popover](site-settings-popover)

^ GitHub interface from GitHub, Inc. Extension icons from Google, Anthropic, OpenAI, 1Password and Apple. Sidebar icons from Apple, Swift.org and WebKit.org.

The redesigned Site Settings popover puts four actions at the top. You can save the page, capture the visible area or the full page, and open the site’s permissions in Settings. Your extensions appear below in a grid of tiles with badges. The plus button opens the Web Store.

The rows below show the site’s engine, pop-up and developer tool settings. Allow AI on This Site appears when you can use the page reader or ask questions about the page. With Always Open in This Space, you can now see and change where the site opens. The new Compatibility Mode lets the engine choose the default font for this site across all Personas. Fonts the site specifies stay the same.

> Click the Site Settings button at the end of the address bar.
> Turn on Compatibility Mode to use the engine’s default font for this site.

#### What’s New After Each Update

![What’s New After Each Update](release-timeline)

^ Sidebar icons from Apple, Swift.org and WebKit.org.

Arch now opens Arch Changes once after you install an update with new release notes. A brief summary covers the highlights, and pictures and short guides show you how to try the new features.

> Choose Help ▸ Arch Changes to open the notes again.
> Press ⌘W to return to your page.

#### Keep Mac Awake While Agents Work

![Keep Mac Awake While Agents Work](agent-tasks)

^ Apple Developer documentation from Apple Inc. Sidebar icons from Apple, Swift.org and WebKit.org.

Arch has added a setting that keeps your Mac from going to sleep automatically while an agent works. It’s on by default, so the task continues even if the display turns off.

> To let your Mac sleep during a task, open Settings ▸ AI ▸ Agent Task Settings and turn off Keep Mac Awake While Agents Work.

#### Redesigned Developer Tools for Chromium

![Redesigned Developer Tools for Chromium](page-inspector)

^ Website from Swift.org contributors. Sidebar icons from Apple, Swift.org and WebKit.org.

Chromium’s redesigned developer tools now use Arch’s colors and controls. The tabs and navigation take up less room.

You can now inspect a page in 3D View, wrap long lines, and expand all items at once.

> On a Chromium page, press ⌥⌘I or choose View ▸ Developer ▸ Show Developer Tools.
> Use the new bar above the tools to move them to the left, right, bottom, or a separate window.

#### Cooler Grays and Clearer Drop Targets

Arch now uses a slightly cooler gray in light and dark modes, including in private windows. When you drag an item, an outline in your accent color shows where you can drop it.

> Drag a link from another app over the sidebar to see where it can open as a new tab.

#### Apple System Font by Default

![Apple System Font by Default](engine-default-font)

^ Google Search from Google. Sidebar icons from Apple, Swift.org and WebKit.org.

On both Chromium and WebKit, pages that don’t specify a font now use the Apple system font for body text and headings in place of a serif font. Pages keep any fonts they specify, and code and form controls keep their usual fonts.

> To use the engine’s original font on a site, open Site Settings at the end of the address bar and turn on Compatibility Mode. This applies to that site across all Personas.

#### Browse and Search Flags

![Browse and Search Flags](search-flags)

^ Sidebar icons from Apple, Swift.org and WebKit.org.

Flags now groups switches by topic and keeps the sidebar in view as you scroll. The new search field narrows the list to switches that match your search.

> Open flags:// and choose a topic in the sidebar or type in Search Flags.

#### Licenses and Agreements

The new Licenses and Agreements page in Settings lists Arch’s own license and those of the open-source projects included in this version. You can read the license text for the Chromium Embedded Framework, projects included in Chromium, and Swift packages. The page also lists notices for the trademarks and symbols Arch uses.

About Arch now lists build, engine, and installation details in a separate group, with one item per row.

> Choose Settings ▸ About Arch ▸ Licenses and Agreements.
> Select a project to read its license.

- Arch no longer asks for your keychain password in Chromium tabs. If your keychain would have required approval, you may need to sign back in to sites in those tabs once after this update.
- Picture in picture now starts automatically only when the video page goes out of view. While the video is visible on a second display, it keeps playing on the page even as you work in another window.
- When the sidebar is hidden, the Library button now appears at the bottom left of the page during downloads and stays there until you check completed downloads. It matches the Space color and slides back out through the same corner.
- Plugins without permission to read tabs can now see a tab’s title and address only on sites you’ve allowed them to access.
- Arch now asks you to confirm before giving a plugin access to all sites ending in .co.uk, .github.io, or another shared suffix.
- Handoff now removes any user name and password embedded in a page address before sending it to another device.
- When you navigate a list with the keyboard, a ring now highlights the current row.
- When several media cards play in the sidebar, pointing at them now spreads every card out in full, not only the bottom one. A card that comes or goes now rises into place or sinks away while it fades, instead of being cut off just above the bar at the bottom of the sidebar.
- The sidebar’s media card now stays in view when you switch Persona or Space.
- Clicking the address bar now moves it across the edge of the sidebar toward the command palette. A shaded outline marks its place until it returns.
- When you open or close a sidebar folder, its contents slide and fade together while the selected tab stays visible. Rows and dividers below the folder move with it.
- With Increase Contrast on, Arch now outlines menu buttons and list rows when you hover over them. The outline also appears on open menu buttons and selected rows.
- Arch now shows its questions above Settings, setup screens, and dialogs so you can see and answer them. Closing the window also dismisses the question.
- Bringing a tab over from another window no longer leaves a blank frame. If you select a different tab during the move, your last selection stays active.
- You can now type on a Chromium page as soon as you bring its tab over from another window. If you click a different text field during the switch, you can keep typing there.
- On Chromium pages, the History menu now takes you to the page you choose even when the site overrides the browser’s history controls.
- When you open an HTML file from Finder with Arch, it now opens in a new tab.
- Arch can now close a WebKit tab or unload its page even when the page is waiting for you to dismiss an alert, confirm a choice, or enter text.
- When you move a Chromium tab to another window, its docked developer tools now follow it. Outside split view, the original window shows the page and tools together in one blurred preview, or dims them if Reduce Transparency is on.
- Web Inspector reopens in its last position and regains its previous size when a tab returns from a smaller window. On macOS 26 and later, docking it on either side aligns its toolbar with the top of the page.
- While an agent waits for your reply, the dot in the page’s top corner and the agent’s row in the agents card now slowly brighten and dim in gray instead of showing a dot in the accent color. The agents card now shows its title without an icon.
- Flags now shows group and feature names in Korean alongside the original private API names. Product names such as WebKit, Chromium, and macOS stay in English, and the lines between rows are lighter.
- When you press ⌘F, the edge of the find bar stays hidden until the magnifier starts to expand. When you click the close button or press Escape, the bar fades as it slides past the page’s right edge without covering the sidebar or nearby panels.
- Opening the library no longer leaves a gap between the sidebar and the page. The sidebar, page and panels dim evenly without showing through one another or darkening the surrounding margins.
- The Korean interface now chooses the correct particle after inserting a name or value into a sentence.
- The Korean interface now uses consistent names for Flags and for Pinned Tabs, the grid at the top of the sidebar.
- When you expand a page in the agent panel, it now grows from its preview without jumping. The page fades back into the preview when you close it.
- HTML replies in the agent panel now fit their content without leaving a large empty space below it.
- When you switch lists in the library, they now slide in and out at the divider beside the sidebar.
- The Find bar, Library button, zoom indicator, and other controls that float over the page now cast smaller, lighter shadows.
- Code blocks in agent replies now use the same highlighting colors as Arch’s built-in pages. Selecting a formula in a reply gives it the same highlight as selected text.
- The back button in Settings now shows just a chevron and the previous screen’s name, such as General, in a muted color. VoiceOver still announces the full action, such as “Back to General.”
- Search Settings has moved up to just below the window buttons, level with the address bar in a browser window.
- Empty pages and the agent panel now use the same background shade in both light and dark mode.
- In Settings ▸ Tabs & Appearance ▸ Pinned Tab Layout, the preview tiles now match the background color of pinned tabs.
- When you close the agents card, its title and rows now stay visible until the shrinking card covers them.
- Deleting a Persona during a WebKit download no longer causes Arch to quit unexpectedly.
- Leaving Agent Tasks open in Settings no longer overwrites instructions an agent saves, including instructions for individual pages.
- When two frames on a WebKit page request passkeys at the same time, each frame now receives the response to its own request.
- When the same tab is selected in several windows, agents now act in the window showing the page. This applies when they stop or reload the page, toggle developer tools, open the Space’s home page or close other tabs.
- On Chromium pages, Arch now turns off an agent’s network rule if it takes too long to check a request, so the page can keep loading.
- If you try to close a Chromium tab more than once while the page asks whether you want to leave, Arch now applies your answer to every close request.
- The find bar now opens only in the window showing the page.
- When you return to a tab from its sidebar media card, you can now type on the page right away.
- Plugin secrets now stay in the field until Arch saves them successfully. If saving fails, you can try again without retyping the secret.
- Saving changes to an AI provider in Settings now keeps models Arch found while you were editing the provider.
- New spending limits and model prices in Settings now default to the currency you already use for model prices.
- WebKit now recognizes sites at IPv6 addresses and shows the correct address when they request permission.
- Choose Exported File… now opens the file picker even if you select it immediately after importing from another browser.
- The AirPlay list now opens above the media card so you can still reach the Relaunch to Update button.
- Opening a menu no longer makes other menu buttons look open.
- After a WebKit page crashes, its tab no longer shows that audio is playing.
- Choosing Stop during Check Compatibility for Claude Code or Codex in Settings no longer shows an error.
- If Arch can’t read your Mac’s title bar setting, double-clicking the title bar of a separate developer tools window now zooms the window.
