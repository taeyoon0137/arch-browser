<!--
Arch's release notes, which Arch Changes shows (Help ▸ Arch Changes, whats-new://; docs/updates.md, What's New and Changesets). WhatsNew.md is English; ko.lproj/WhatsNew.md is Korean.
scripts/changeset.py release writes them from .changeset/ before each release: a "## yyyy. m. d." heading for each release date and, under it, a "### x.y.z" heading for each version released that day, the newest first. Under a version, up to three "* " lines that sum it up come first; each feature is a "#### " title, an optional "![title](name)" screenshot (WhatsNew-<name>-light.png and -dark.png beside this file) with an optional "^ " line under it that credits what it shows, its paragraphs, and "> " lines on how to use it; the version's fixes follow as "- " lines.
Arch opens the page once after an update whose newest version the user has not seen. Edit a released entry here if it needs it; add new changes as changesets. Comments like this one never show.
-->

## 2026. 12. 28.

### 1.5.0

* Arch now introduces a redesigned setup flow with a new sound, animation, and theme choice.
* Arch now adds release notes on the website after updates, with earlier notes and shareable version links.
* Arch now gives each agent its own color and updates the logo across Arch and the website.

#### Welcome to Arch

Arch now opens setup across the browser window with a short animation and a new sound. Choose Light, Dark or System, then bring over your browsing data or start fresh. New profiles start in Light unless you already chose an appearance.

> Click during the introduction to skip it. Use the pause button at the top right to stop the background motion.
> Turn off Play Sound Effects in Settings ▸ General ▸ Sound to silence Arch’s sound effects.
> Choose Help ▸ Welcome to Arch to reopen setup.

#### A Color for Each Agent

Each agent now has a color of its own. The glow around the tab it uses and its cursor on the page share that color, so you can tell agents apart when several work at once. The cursor also takes the shape of Arch’s new logo.

When agents share a tab, the glow shows all their colors and the cursor takes the color of the agent that acted last. Colors repeat once more than six agents have worked since Arch opened.

> Ask an agent to work in a tab, then look at the tab in the sidebar and the edge of the page.

#### A New Logo for Arch

![A New Logo for Arch](arch-logo)

Arch has a new logo, and the app icon is redesigned to match. You’ll see the new icon in the Dock and in Settings.

> Choose Settings ▸ About Arch to see the new icon up close.

#### Release History on the Website

Arch now opens release notes on the Arch website after an update. You can read earlier notes there and share a link to a specific version.

> Choose Changes on the website or Help ▸ Arch Changes in Arch.
> Click a version number and copy the page address.

#### Personal Instructions in Codex

Arch blocks Codex from automatically reading your global AGENTS.md or AGENTS.override.md by default. You can let Codex include those instructions in new agent tasks.

> Turn on Let Codex Read Your Personal Instructions in Settings ▸ AI ▸ Agent Tasks.

- The introduction at first launch now begins with a pointer that stops at the center of the screen and clicks. The Arch window opens from that point as the pointer turns into the logo.
- When you switch Spaces in the sidebar, the Persona and Space names now move with the tabs.
- The Arch website and its link previews now show the new logo. In apps that play animated previews, the light behind the logo moves.
- The Arch website now provides a wide image for link previews. When you move between the homepage and the plugin guide, the preview title and address follow the page you’re reading.

### 1.4.0

* Arch now introduces Protected Input for Agents, sending text or passwords without exposing them in chat.
* Arch now adds a new website and plugin guide with offline reading, plugin permissions, and a sidebar counter example.
* Chromium developer tools now let you focus the 3D View canvas with Tab and use the keyboard to navigate it.

#### Protected Input for Agents

Arch now lets a separate program supply text or a password without putting the value in the agent conversation. The agent uses a one-use reference to fill a matching field on the specified HTTPS site. Arch leaves submission to a separate step.

The site receives the value. Existing page permissions still determine what the agent can read afterward.

> Pipe the value to arch-cli provide-input with the field type and HTTPS origin.
> Give the agent only the returned reference and identify the field. Enter the value yourself on a secure keypad.

#### Arch Website and Plugin Guide

The new Arch website brings the Mac download and plugin guide together. Follow the two-file example to add a counter to the sidebar, then look up the permissions your own plugin needs. You can also download the guide to read offline.

> Open arch.taeyoon.xyz and choose Plugins ▸ Add a sidebar counter.

- In Chromium developer tools, you can now press Tab to focus the 3D View canvas. Use the arrow keys to rotate, Shift with the arrow keys to pan, and + or − to zoom in or out.

## 2026. 12. 25.

### 1.3.3

* Arch now keeps Claude Code and Codex script access tied to the agent, so prompts are no longer repeated.
* Arch now shows agent and external program folders in the sidebar, with agent marks and folder names.
* Arch now closes unused agent and outside-program tabs after a set time, with keep options and countdowns.

- Tabs that agents and outside programs leave behind now close after 30 minutes without use, or within 5 minutes once the program quits if you never looked at them. The sidebar marks folders that outside programs opened and shows how long each tab has left. Choose “Keep” to make a tab or a program's whole folder yours, or ask the agent to open a page without a time limit.
- Scripts that Claude Code or Codex runs now use the access you gave that agent, so Arch no longer asks again for each script.
- An agent's folder in the sidebar now shows the agent's mark, and folders that Claude Code and Codex open carry those names.

## 2026. 12. 24.

### 1.3.2

* Arch now keeps extension popup images and buttons in their own colors on Chromium tabs.
* Arch now shows smaller extension icons in the site settings popover.

- On Chromium tabs, images and buttons in an extension's popup, such as 1Password's, now keep their own colors instead of looking washed out, and the popup's glass still shows behind them.
- Extension icons in the site settings popover are now a little smaller.

### 1.3.1

* Arch Changes now starts each version’s fixes collapsed.
* The open button now shows how many fixes are in each version.

- In Arch Changes, every version’s fixes now start closed, and the button that opens them says how many there are, as in Show 176 Fixes.

### 1.3.0

* Arch now adds issue reporting from agent work and clearer agent cards and steps.
* Arch now improves agent reliability across files, tabs, permissions and outside programs.
* Arch now introduces Device Preview screenshot mode for cleaner Chromium screenshots.

#### Agents Suggest Reporting Issues

When something in Arch doesn’t work as it should, or could work better, while you work with an agent, the agent now offers to report it on GitHub. If you agree, it writes a draft without your private details and posts it only after you confirm the text.

> Tell the agent in the agent panel what went wrong in Arch or what you’d like it to do.
> Read the draft, ask for changes, then confirm it.

#### Screenshot Mode in Device Preview

On Chromium pages, Device Preview's status bar now shows your Mac's battery and Wi-Fi along with its time. When you want a clean picture instead, Screenshot Mode shows 9:41, a full battery and full signals.

> Open the menu that says Browser or Web View in the bar over the preview. In a narrow pane, it’s inside the … menu.
> Choose Screenshot Mode. Choose it again to go back to your Mac's status.

- Agent Activity now names the model a plugin’s agent run used, shows a short code for the reason a run was refused, such as noTab, and shows in your language how each step ended. Its filters return to All when the program or site you picked has no activity left.
- Agents now receive every part of a long text file, also in languages such as Korean. Long lists of tabs, Spaces, history and downloads arrive shortened, with a count of what was left out, instead of failing.
- Agent cards now list their answers as rows to choose from, and show what the change affects and its new value with icons below the title. To have the agent do something else instead of a step it asks about, write it in the message field, or in the reply field on an outside program’s card. The cards no longer offer Allow on This Page, and in conversations you start in Arch they no longer offer to allow only the site. With Ask Before Acting, an agent there asks again for each step on a page unless you choose Always Allow. An outside program’s card can still allow the site for the session. The cards also no longer have Take Over or the combined Deny and Stop. Use Stop in the agent panel or, in conversations you start in Arch, Take Over in the session menu.
- Agent steps now show whether a tab was really closed, muted or moved to the other engine, and name what could not be done. A click or read that a page’s dialog held back no longer shows as done, and opening another page in one of your tabs no longer shows as failed.
- An agent’s tab now shows one download card and one card for opening another app at a time. While a card waits, Arch stops other downloads or app links from that tab without asking about them later, and tells the agent, which has to start them again. A change to a tab that no longer exists fails without asking you.
- Agents can now use buttons built as web components, links in SVG images and menus that open under the pointer, and can type and press keys in fields covered by their own suggestions. Sending a form to the same site no longer counts as sending it to another site when the address has a port number.
- An automation’s agent runs now need page access for the tools that save or print a page, or use an open page’s site storage or network log. Page commands, which can also print, and clearing a site’s data work as before. If a run is refused after this update, turn on Let Agent Runs Read Pages for a shell script, or open and save an automation that a program added. Agent runs that arch-cli or a plugin starts need page access for the same tools. An automation written in JavaScript is now listed as failed with the reason when its agent run is refused, while a shell script is still listed by its exit status.
- More of the cards that ask about an agent’s change now name the exact window, tab, Space or Persona, and show in full what changes, such as a web address, a setting’s new value or a script. When an agent hands you a tab, the sidebar also shows the tab’s title.
- Testing an automation for Space switches on a tab outside any Space now tells you to choose a tab in a Space, and a test that changes nothing is no longer listed as having renamed a tab. arch-cli hooks list shows the most recent run, and when an agent turns the script Arch generated into the automation’s own script, it now stays that way.
- When an agent wants to write a file, run a command or add an automation with a JavaScript script, the card now shows the text, command or script in full, up to 100,000 characters, and scrolls when it is long. For an automation that runs a shell script file, the card shows the file’s path, not its contents.
- The sheet for an automation that a program proposes now says whether it uses only titles and addresses or page text too, and names the kinds of actions its agent can take, such as clicking, saving the page or changing tabs. If Arch won’t keep a record of what its agent does, the sheet says so.
- Many more agent steps now have a readable name in your language instead of the name of a tool. A step that you refused, or that failed, no longer reads as if it had been done.
- On agent cards and steps, buttons, links and fields without a label now appear in your language instead of as page code. Buttons built as web components show the text on them.
- If the page or target that a change uses, such as the page to print or to run a script on, changes while a card waits for you, Allow no longer applies the change. The agent is told that it changed.
- An agent that runs on a model with your API key now sees the titles and addresses of your tabs when it lists them, including the tab you are viewing and tabs whose page isn’t loaded.
- Saving an automation in its editor no longer removes agent tools that the editor has no switch for. The editor now lists them under Allowed Actions.
- More agent steps and cards, such as saving cookies to a file or running a script, now appear in Arch’s language. Pressing Stop while a card waits no longer leaves a line saying that you denied it.
- Automatic picture in picture now closes as soon as its video shows again in any window, and starts with the page you left last. You can also start picture in picture for a tab whose page another window is showing.
- If another download already uses the name an agent saves a page under, the agent is now told instead of Arch opening a save panel. It is also told when the folder doesn’t exist.
- In Device Preview, the time, Wi-Fi and address stay readable as a page with a dark banner scrolls, and a bar that a page keeps at the top or bottom fills the screen to its edge, as on an iPhone. The buttons and status marks are the size they are on the device, the camera cutout shows without a device frame, and in Web View the page scrolls on under the status bar.
- If an agent can’t add text to the end of a file, it now leaves the file as it is instead of replacing it. Reading a large file no longer makes Arch pause.
- Turning off Allow Other Programs to Use Arch now also ends sessions that other programs run with an API-key model, and those programs are told why. A permission mode that you change yourself stays, even if you then allow a waiting card that changes only other permissions.
- Agent conversations now keep their place in the list unless something new is said. A conversation you delete while it works stays deleted, and an archived one that can’t start stays archived.
- When you make a feature with AI, the AI now knows how to add panels, commands that take text, messages with the page, and AI answers that arrive piece by piece.
- An agent now receives your Page-Specific Instructions the first time it looks at or clicks something on a matching page, even if you had already opened that page yourself.
- When a click in a tab that an automation’s agent run opened leads to a page that opens slowly, the run can now go on working there.
- A name you give a file in the save panel, or one that an agent chooses, now stays, and a second copy of an archive is named like backup 2.tar.gz. Automatic renaming no longer touches another file that has taken the download’s place.
- Tabs in a private window no longer unload after the time you set for favorite and pinned tabs. Automations and plugins that you allow there also treat them as open tabs.
- A plugin command that an agent runs now receives everything the agent passes to it, and doesn’t run if its tab or Space has moved to another Persona.
- If the Keychain refuses the new key of an AI connection, Arch now leaves the whole connection unchanged and shows the reason in the sheet. A provider that an agent adds is handled the same way.
- When two Personas or Spaces have the same name, an agent’s change no longer goes to the first one. The agent has to say which one it means.
- A tab that moved to Chromium for a passkey now stays there when you cancel another request. A tab that unloads while it waits to switch engines stays unloaded until you open it.
- Next Tab and Previous Tab now skip a folder’s tab while a small window shows it, and agent tabs that the sidebar doesn’t list. Switching Spaces no longer selects them either.
- On WebKit, an agent’s network rules now take effect on the first page that a tab shows after it switches engines or opens again, though the page’s very first requests can still go out.
- An agent that you start in a private window can now see that window and work with it.
- Refresh Models now brings in every model that a provider offers, without empty or repeated names. If you change the connection in the meantime, a late answer is no longer added.
- When a cookie that an agent sets for a page isn’t stored, the step now shows as failed. Session cookies that an agent imports no longer expire right away.
- In Device Preview, the area beside the page on a folded iPhone Duo keeps the page's background or continues the page's own sidebar for the full height of the screen, instead of changing color with the content that scrolls past. The time, battery, Wi-Fi and signal there look as they do on the device, and the unfolded screen now shows the battery and signal around the Wi-Fi.
- When an agent wants to handle a page’s network requests, the card now says whether it records, blocks, redirects, answers or changes them, and shows the new address or reply.
- Agents can now read and use the pop-ups of extensions on WebKit pages.
- Cookies that an agent sets or deletes now change in both Chromium and WebKit tabs of the Persona, so you may be signed in or out in tabs of the other engine too.
- While a Peek is open, Back, Forward and Reload in the sidebar and in small windows now act on the page in the Peek, and clicking them no longer closes it. The Peek’s … button also opens its menu instead of closing the Peek.
- Agents can now turn Play Sound Effects on and off. When a setting can’t be changed, such as relaunching without a new language, Arch now refuses instead of reporting success.
- The Google account list now closes when you click its title, stays open while Arch reads your accounts again, and no longer covers the page during Capture Region. Switching accounts on a Photos or Gemini page whose address has an account number, such as /u/1/, opens that account’s start page.
- The agent panel shows a reply’s buttons once, under the finished answer, instead of under every passage. The buttons of earlier messages appear when you point to them. A copy button shows a check mark after you click it.
- Agents can now read pages where an emoji falls at the end of a long button name, and they click links that wrap onto a second line in the right place.
- An automation that runs only on some sites and leaves others out now shows both, and saving it no longer drops the sites it leaves out. You can no longer save one for chosen sites without naming any.
- When a Google service sends a new tab to your first account, the account you use in that Persona no longer changes, and pop-ups and addresses you type without an account now open with it. An account number that you type yourself is kept.
- If an outside program’s or a plugin’s agent run has to ask before it renames a tab while it is running, the card now appears in your language with the site and the new name. A dry run no longer asks before it starts.
- The sheet that asks about an outside program now says that sensitive actions ask again only when you choose Ask Before Acting, and that access also covers the scripts Python and similar programs run. arch-cli run in a Homebrew shell is now named after the program that opened the shell, such as your terminal app, so Arch asks about it once more.
- The list of shared tabs in the agent panel now shows the name of each shared tab in the session’s tab range, including tabs from other Personas, and shows Unavailable tab for shared tabs outside it. The open list also grows as you share more tabs.
- Page-Specific Instructions now also apply to addresses that end in a slash and to sites with names in other scripts, such as Korean domains.
- Agent replies now show prices followed by code as text instead of a formula, and keep the text after a short code snippet out of the code block. A table that contains a lone backtick now shows every column.
- Forms on Google pages are now sent just as you filled them in, and addresses with characters such as %2F or %2B open the right page. Sites whose names only resemble Google’s no longer show the account tab.
- You can now save a shell script automation that uses page tools with page reading turned off, and Arch removes those tools from it. If its script or interpreter can’t be read for a moment, only that run fails and the automation stays on.
- Images in agent replies now load without cookies, so the server that holds an image can’t recognize you by them. They appear again a moment after you reopen the panel.
- AI usage and your monthly spending limit now also count what a provider had reported for a reply before it stopped or failed. Totals can be higher than before, and a limit can be reached sooner.
- Edit Existing Rule… now fills in that rule’s site, Space and window. Always Open This Site In keeps localhost and www.localhost apart, and tells you which rule a page follows even if only www. differs.
- On WebKit pages, clicking an extension now opens its pop-up even while an agent still has that pop-up open for the tab. The agent’s steps and cards also call the pop-up by its title instead of a long identifier.
- Clicking a task’s name in the agent panel now lets you type a new one right away. When you archive the task that the panel shows, the panel no longer says it was deleted.
- On Chromium pages, links whose address contains both a character such as | and an escaped one such as %20 now open at their exact address. Bookmarks, history and downloads keep that address too.
- Deleting a Persona or merging it into another now also deletes its agent conversations and their scheduled pings, and the card says so before you confirm.
- Session titles are no longer cut off at a dot in a site or file name. A title that Arch makes is now kept after you reopen Arch, and never replaces a name you chose.
- Find Previous now goes backward even when the find bar was closed, and the count disappears as soon as a WebKit tab goes to another page. Ask Agent to Find now works once the results for the text you typed last are in.
- In Device Preview, an iPad's status bar now also shows the date, and the browser's name in Browser, with the time, battery and Wi-Fi where the iPad has them. An iPhone SE's status bar shows the carrier on the left and the time in the middle, as the iPhone does.
- When an agent renames an open pinned tab, the pinned tab itself now gets the new name. A folder that doesn’t fit into another Space’s folder now stays where it is.
- Bookmarks and history from a file now go to the Persona you started the import in, even if you switch windows meanwhile. Importing from Settings no longer opens a main window you closed.
- Scheduled pings now stay in the list when their conversation can’t be read for a moment, keep their exact time when you edit only the message, and end on time after you change time zones. A failed ping leaves one error line instead of one every 30 seconds.
- If the first sync runs after you pin a tab, Remove from Pinned Tabs now still returns the tab to its Space instead of closing it, as long as you haven’t quit Arch since pinning it.
- An automation that an agent proposes without naming a place now runs in the tabs the agent can use.
- Agents can now read frames from other sites in a WebKit page while another frame keeps reloading.
- arch-cli now accepts -- before a value that starts with a hyphen, numbers screenshots taken within the same second, and passes its output on without delay. After setting up Codex, it shows how to give yourself more time to answer.
- An extension with separate Chromium and WebKit packages now follows the one Allow in Private Windows choice you see in both. If the two differed before, one of them may start or stop working in private windows after this update.
- When several questions follow one another, the next card is now ready for typing and clicking, also over windows such as Settings. In split view, a question from one page appears even while another window shows the other page.
- Favorite tabs that sync from another Mac now show their site’s icon before you open them. When only the title of a tab’s saved page changes, its history and muted state are kept.
- HTML in an agent’s reply can no longer open a tab or leave its place on its own. Links, buttons and tabs work when you click inside it, and pages open in Arch.
- When an import adds nothing, its result now says whether you stopped it, it left out extensions for the Agents Persona or it skipped search shortcuts, instead of always saying that Arch had everything. An import that you stop no longer announces extension reviews that won’t open.
- Downloads in a private window now follow the download settings you have at that moment. Files with the same name that you download in different windows at once get separate names.
- A repeating watch on a tab now alerts only when the text or address newly appears, not over and over while it stays.
- When Arch can’t save your edits to an automation or can’t delete it, the automation and its earlier script now stay as they were, and Arch says why.
- A tab you muted now stays muted after Arch unloads its page, and you can unmute it from its row in the sidebar.
- Reading an automation’s Recent Runs in Settings with VoiceOver no longer makes Arch quit unexpectedly. VoiceOver now reads the date and result of each run.
- A WebKit tab that Arch restores while you are offline, or whose page stops unexpectedly, now keeps its address and title, and Reload opens the page again.
- History now keeps each page’s own title. A page that loaded quickly in WebKit could be saved without one, and going back in Chromium could save the title of the page you left.
- When you move a small window that an agent handed you to another Space and then open it in the main window, its tab now appears in that Space’s list. Merging Spaces or Personas no longer leaves a small window with a different tab or with none.
- When installing a package from an extension’s own page fails, the reason now appears there. In the Web Store sheet, the field for a link stays until you try again instead of disappearing as you type.
- After an import, the result now names what couldn’t be saved, such as part of your history or a search shortcut, and counts only what was added.
- A plugin’s background script can no longer open another app or go to another address on its own.
- Pressing the start button or Return twice in a row no longer starts the same agent task twice.
- Chromium tabs can now load Widevine, the copy protection that many music and video sites use. A site that accepts only browsers certified by Google may still refuse to play.
- If a plugin can’t be removed, as when the Keychain is locked, it now keeps its settings and access. When an update or sync takes away a plugin’s permission for agent tools, the access that agents had through it ends too.
- Clearing your history while an import is adding to it no longer brings the cleared pages back, and quitting Arch while the import is adding history keeps the history of every profile.
- On WebKit pages, the find bar’s count now includes phrases that the page’s code splits across lines or pads with extra spaces, words with curly quotes, and accented letters that you typed without the accent. When you go to another page with the find bar open, Arch searches the new page for the same text.
- Programs connected to Arch now see that writing files and running commands can change things, so they may ask for their own confirmation. What Arch allows stays the same.
- More sites now show their icon, including those whose icon address contains special characters or whose icon is written into the page itself. Artwork with such an address now appears in macOS’s Now Playing.
- Quitting Arch now also asks first while a private window is downloading a file. If a new download or terminal task starts while Arch asks whether to quit without saving, Arch asks once more.
- An AI connection can no longer be saved with a limit of 0 or less, and its sheet now says which field to correct.
- Importing from a browser whose reading list is damaged no longer brings back items you had removed. Arch says that it can’t read the list.
- An extension that you replace with a new package while Arch is still loading the old one now stays on. Extensions that read your tabs now see a new order of Pinned Tabs right away.
- Turning sync on again after you lost its iCloud account or data now starts from the beginning. Showing tabs from your other Macs no longer holds up sending your changes.
- If you merge a Persona while an import is still adding history to it, the rest of that history now goes to the Persona you keep.
- A WebKit tab whose first page can't be reached now keeps its address, so you can reload it once the site is back. Before, the tab forgot the address and showed your search engine's home page the next time you opened Arch. A tab or window that a page opens still shows no address in that case.
- The bar above Device Preview now marks each menu with an arrow and shows the device's symbol beside its name, where you choose another device. The Frame button shows its name when the pane is wide enough, its pop-up is shorter, and Rotate and Close are larger.
- A program’s connection to Arch no longer breaks off when the program stops reading error messages or sends an unusual error number.
- AI connections no longer disappear when part of their saved limits is missing.
- If you edit a shell script in Settings while an agent is replacing it, your edit now stays and the agent has to read the script again.
- On WebKit pages, Arch now asks again when you cancel opening another app and then click the page’s button once more. In Flags, the item that covers this is now named Pop-ups and links to other apps on WebKit.
- Arch no longer stops responding at an agent’s alert sound when the Mac can’t play sound at that moment.
- When an extension works with an app on your Mac, the guide in Settings now describes the app that will actually run. Replies that arrive before an oversized message are no longer lost.
- Websites whose addresses start with http:// now open in WebKit tabs. Before, the page stayed blank.
- The panel of an outside program now opens at its latest step and keeps up with new ones. It stays put while you scroll up to read earlier steps.
- A plugin that can use AI no longer receives the address of the page you left when that site is one of your Sites Excluded from AI Features.
- When Arch can’t read your saved website permissions, it no longer overwrites them, and sites may ask again until it can. A damaged file is kept beside the new one.
- Bookmark files with unusual attributes or quotation marks now import with the right names and addresses, and fewer valid files are turned away.
- Automations that run when a tab opens no longer run again when you move a tab to Pinned Tabs or back to its Space.
- When only a small window is open, an agent’s page in the background no longer makes a main window open.
- Allow now works for an outside program even if its first connection has already ended. The notification about the request goes away once the request is settled.
- After you install a plugin in several Personas, the result no longer lists a Persona that you deleted while it was installing.
- When Arch can’t read your site rules, it now leaves them as they are, and Settings says that this copy of Arch can’t edit them.
- Arch no longer quits when an agent asks for a part of another conversation that doesn’t exist.
- When Claude Code or Codex is signed out, the error now asks you to sign in to it in the terminal instead of mentioning an API key.
- On Chromium pages, Copy Image now also works for images embedded in the page itself that it used to skip.
- An AI connection can now use a model server running on your Mac at an address such as http://models.localhost. Before, every request to such an address failed.
- In answers about a page and in agents’ replies, code no longer shows an extra backslash, and bold text after a lone backtick now shows as bold.
- The links under an agent’s reply now also list tabs that the agent looked at only in outline, not just those whose text it read.
- A script that an agent started but that didn’t finish now stays in the conversation with the tab’s title and the reason.
- While Arch checks Claude Code or Codex again, the connection sheet now says so instead of showing the earlier version and sign-in. Changing a field clears the results of earlier checks.
- If the window’s Persona changes while the command palette is open, the palette now shows the new Persona’s history and keeps what you typed.
- When the shell ends, Arch’s terminal now shows its last output before the line that says so, and that line appears in Arch’s language. Text whose underline has its own style or color no longer turns italic or takes on other colors, and your place stays put while you read earlier output.
- A link that you drop on the sidebar now opens in the Space you dropped it on, even if you switch Spaces right afterward.
- More error messages for installing plugins and extensions, making features with AI and running automations now appear in Korean.
- After a WebKit page stops working, shortcuts such as ⌘T, ⌘W and ⌘R now work, and Return reloads the page.
- Import from Browser now says why a browser’s open tabs can’t be read, and lists each profile once.
- When the Keychain can’t be read, a plugin’s secret now shows as Unknown with the reason instead of Not set.
- While a card that covers the window, such as Clear History…, waits for your answer, shortcuts such as ⌘Z, ⌃Tab and pressing ⌘F twice no longer act on the window behind it.
- AI usage and spending limits now stay when you change your Mac’s calendar, such as to the Buddhist or Japanese one.
- Import from Browser now keeps your checkmarks and the Persona you chose when you open System Settings from it to allow access and come back.
- If Arch can’t read your site search shortcuts when it opens, it now keeps that file aside instead of replacing it with the default shortcuts.
- Cards that mention a 2FA code now carry the same notice as cards that mention a password.
- On WebKit pages, with User style sheets (Arch’s engine defaults) turned off in Flags, Arch’s default fonts now also apply to local HTML files and to the site you open after one that uses Compatibility Mode.
- A plugin’s web request now stops at its time limit even while Arch is still looking up the address.
- When iCloud refuses to delete a synced item, Settings ▸ Sync now says so, and Arch tries again later instead of over and over.
- When you type in another window and come back, the new tab field and Find now take your typing again right where you left off. Before, you had to click the field first.
- While Arch is open, a Pinned Tab’s icon no longer turns into a globe or into the icon of another Pinned Tab on the same site.
- Choosing a result such as Agent Tasks or Saved Website Permissions in Search Settings now scrolls to that section and highlights its title. The Notifications result leads to the Permission filter when Arch’s notifications are already on.
- After you allow the AI provider an automation uses, Settings no longer keeps asking you to review it until the next run.
- The time limit of an automation now keeps fractions of a second, such as 30.5.
- When you drag a tab, the highlight now leaves a place as soon as the pointer does. In split view, it moves straight to the other side.
- An entry such as *.app.slack.com under Sites That Open in a Regular Window now also covers addresses of the same site such as api.slack.com.
- If a site search shortcut can’t be saved, its sheet now stays open and shows the reason.
- If you change a plugin’s agent access from Once to Always, it now stays after the plugin restarts.
- When you drop an image on the agent panel in a private window, the copy Arch makes of it is now deleted when you close the window.
- If a session has failed, Send Now now shows the reason and keeps your message instead of appearing to send it.
- The notification about an automation that a program wants to add now goes away once you answer, or when the request ends.
- After you change the language in Settings ▸ General, the Relaunch button now stays until Arch runs in that language, even if you visit another page of Settings.
- On macOS 15 and later, VoiceOver no longer reads parts of the window that are closed, such as the agent panel’s task list after you close it.
- If you prefer Traditional or Simplified Chinese in macOS, Chromium pages now ask sites for it by the names most sites use, such as zh-TW and zh-CN.
- In the site settings, VoiceOver now reads each extension button with the name of its extension.
- In Tab Close Log, pointing at the reason for a tab that moved to another Persona now shows “Moved to another Persona” instead of saying that its Persona was deleted.
- If you pause before you lift your fingers while swiping between Spaces, opening the library or opening the agent panel’s task list, Arch now goes by where you stopped.
- After you print Arch Changes, the lists of fixes that opened for printing fold again.
- The list of extensions now shows a new icon as soon as an update brings one.
- On WebKit pages, the passkey card now closes when you leave the page that asked for it.
- Arch no longer stops responding for a few seconds while it looks for the icon of a page with incomplete HTML.
- Suggested tasks now keep a number at their start, as in “3-line summary”.
- The import buttons in Settings and in setup are now dimmed while an import runs or its result is still showing.
- A session title in the lists that arch-cli sessions prints can no longer change the look or text of your terminal.
- In setup, the switch that keeps your Mac awake while an agent works can now be changed as soon as Arch has read the agent settings.
- In Korean, Arch now picks the right particle after more names written in English, such as Microsoft.
- In Website Permissions, the Search Websites prompt in the search field now goes away when you type instead of staying beside your text.
- Arch no longer quits when you open Settings ▸ Tabs & Appearance ▸ Where Sites Open with a site rule saved.
- When Arch can’t open its profile at startup, its Dock menu no longer offers a new window, which used to make Arch quit.
- Long API names on the Flags page now wrap instead of running past the edge of their row.
- Arch no longer quits when an agent asks to keep the Mac awake for an extremely long time.
- When ⌘= belongs to another Arch command, restoring the default shortcut of Zoom In no longer takes ⌘= away from that command.
- Arch no longer quits when several downloads report impossibly large sizes.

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
