# Google Accounts

With several Google accounts signed in, a Google address that names no account opens the first one, account 0. A link from another site or app, or an address the user types, therefore lands on account 0 even while the user works in another account. Arch keeps the account each Persona was using, shows which account each number maps to, and switches accounts from a tab that hangs from the top of the page. Row 78 in `docs/features.md`.

## Per Persona

- Each Persona has its own cookies, so it has its own Google sign-ins and its own current account. A private window and the Agents Persona keep none, and their pages are left as they are.
- The current account is an index: the `N` in `/u/N/` and `authuser=N`. A committed main-frame page of a Google service that names an index makes it current. Choosing an account in the account tab's list also makes it current.
- `google-accounts.json` in Arch's data folder keeps each Persona's index. Sync does not carry it. Deleting a Persona removes its entry at the next launch, along with the Persona's other data.
- Settings ▸ Websites ▸ Google Accounts has the switch, Keep the Google Account Each Persona Last Used, that turns the feature off (`GoogleAccounts.keepsAccount` in the app's defaults; on by default).

## Addresses

`GoogleAccountAddress` treats every Google host as a service page, except the sign-in pages at `accounts.google.com`, the account menu's frame at `ogs.google.com`, and Google Search's own hosts (`google.com`, `www.google.com`, and their country domains, with Maps and the bot check under them).

Some services take the account as a `/u/N/` segment in a known place. Chromium's own source names these forms:

| Service | Form | Chromium source |
|---|---|---|
| `mail.google.com` | `/mail/u/N/…` | `chrome/common/url_constants.h` |
| `drive.google.com` | `/drive/u/N/…` | `chrome/browser/ash/file_manager/file_manager_string_util.cc` |
| `calendar.google.com` | `/calendar/u/N/…` | `chrome/browser/ui/omnibox/omnibox_pedal_implementations.cc` |
| `docs.google.com` | `/document/u/N/`, `/spreadsheets/u/N/`, `/presentation/u/N/`, `/forms/u/N/` | the same file |
| `keep.google.com` | `/u/N/` | the same file |
| any Google page | `authuser=N` | `chrome/browser/ui/lens/lens_overlay_query_controller.cc`, whose comment calls `authuser=0` "the default (first) signed-in user in the cookie jar" |

Other services keep a segment through their own redirects. On 2026-12-07, requests without a sign-in showed these forms:

| Service | Form |
|---|---|
| `play.google.com` (Play Console) | `/console/u/N/…` |
| `search.google.com`, `console.firebase.google.com`, `contacts.google.com`, `chat.google.com`, `sites.google.com`, `groups.google.com`, `classroom.google.com` | `/u/N/…` right after the host |
| `merchants.google.com` | `/mc/u/N/…` |

- Mail, Drive, Calendar, and the services in the second table take the segment on any page under their prefix. Docs and Keep take it only on the start pages that Chromium names, so a document such as `/document/d/…/edit` takes `authuser=N`. A page of a listed host outside its prefix, such as the Play Store, takes `authuser=N`. An address that already has a segment keeps its form.
- Any other Google host, such as `console.cloud.google.com`, `analytics.google.com`, `ads.google.com`, `photos.google.com`, `gemini.google.com`, or `myaccount.google.com`, is read the way Chromium reads any Google page's account (`components/enterprise/connectors/core/content_area_user_provider.cc`, `components/contextual_tasks/public/account_utils.h`): `authuser` first, then a `/u/N/` segment anywhere in the path. A page that already has a segment keeps it, and any other page takes `authuser=N`. The Cloud console drops a `/u/N/` segment and Analytics answers one with 404, while both keep `authuser`.

## Keeping the account

The page's navigation delegate decides, the same way on both engines: the tab's (`Tab.webContents(_:decidePolicyFor:)`), or the Peek panel's for the page it shows (`PagePreview`). New tabs that Arch opens at an address are rewritten before their first request in `BrowserSession.makeWebContents`, and link previews in `BrowserWindowModel.showPreview(of:engine:in:from:)`.

- Only a navigation's own first request asks. Server redirects, moves back and forward, and reloads go where they lead, as do links that open in another tab; that tab asks on its own first navigation.
- Peek: every page in the panel has the panel's navigation delegate, which applies the same rule. This covers a pinned or favorite tab's link that automatic Peek opens, a Shift-clicked link, a script's popup, and a favorite's preview.
  - The engine creates the page of an automatic Peek link or a popup, and the panel takes it before that page's first request. WebKit loads a link's child page after its UI delegate has adopted it. Chromium creates the browser asynchronously (`CefBrowserHost::CreateBrowser`), and a link's browser starts empty, loading the address with its referrer only once CEF has created it.
  - A rewrite loads the new address in the same page, so a popup keeps its opener.
  - The Agents Persona's previews keep their addresses.
- New tabs that the engine makes for a Command-clicked link get the tab's delegate in the same run-loop turn as the page, before Chromium's first request, as above. Arch's own new tabs already start at the rewritten address.
- The source is the page the navigation starts from: the document the tab or preview committed, or before its first commit the page that opened it, or the page whose link a Shift-clicked preview shows. The engine's own address is not used, because Chromium reports a new page's address before the page loads, which would make a Google link look as if Google's own page started it. A Google page other than the sign-in pages counts as Google's. `accounts.google.com` counts as the sign-in pages. Anything else counts as outside. This includes the app's own loads, such as the address field, bookmarks, pinned tabs, the palette, and Arch's controls, whatever the tab showed. The engines report those loads as `EngineNavigationAction.isAppLoad` and history moves as `isHistoryNavigation`.
- With account `N > 0` current:
  - An address that names no account goes to `N`, unless the sign-in pages started it.
  - An address that names account 0 goes to `N` when it came from outside. From Google's pages it is followed, as when Google's own account switcher goes to `/u/0/`.
  - An address that names another account is followed, and its commit makes that account current.
  - After Arch moves a navigation to account `N`, a commit that lands on another account does not make that account current. This covers a service that drops the account it was given and redirects to its first account. The tab drops the request when its next navigation starts, other than the load of the moved address and that load's redirects.
- With account 0 current nothing changes, since an address without an account opens account 0.
- To rewrite a navigation, the tab cancels it and loads the new address as the app's own load. That load names the current account, so it goes ahead.

## Account mapping

Arch reads a Persona's accounts the way Chromium does, through `https://accounts.google.com/ListAccounts?json=standard&laf=b64bin`:

- The address is `kListAccountsSuffix` in `google_apis/gaia/gaia_urls.cc`, as `GaiaUrls::ListAccountsURLWithSource` builds it without a source.
- Chromium sends a POST with the profile's cookies and `Origin: https://www.google.com` (`GaiaAuthFetcher::StartListAccounts`, `google_apis/gaia/gaia_auth_fetcher.cc`).
- `gaia::ParseBinaryListAccountsData` in `google_apis/gaia/gaia_auth_util.cc` reads the body. It is Base64 text, decoded forgivingly, of a `ListAccountsResponse` (`google_apis/gaia/list_accounts_response.proto`). Field 1 repeats `Account`, with `display_email` = 3, `valid_session` = 9, `obfuscated_id` = 10, `signed_out` = 14, and `is_verified` = 15. Chromium skips an account without an email or an identifier and treats a missing `valid_session` as valid. The first account in the list is the primary one. An empty body decodes to an empty message, which reads as no accounts, as Google answers a profile that no account signed in to.
- The message has no display name, so Arch shows each account as its index and email, as in `1 · name@example.com`, and marks one that is signed out or needs its password again.
- Arch takes an account's place in the list as its index, counting accounts that Chromium would skip. Chromium never maps the list to `/u/N/`. Its comment that `authuser=0` is the first account in the cookie jar matches this order, but a signed-in profile still has to confirm it.

The request runs in the Persona's own profile (`GoogleAccountListReader`). A web contents that no tab shows opens the address, so the GET carries the profile's cookies, and Arch never reads or copies them. From that page's own document, Arch then sends the POST that Chromium sends, with the profile's cookies; its `Origin` is `accounts.google.com`, since a page cannot set it. Arch reads the POST's body, or else the page's own text. The page downloads nothing, follows no address off `accounts.google.com`, and closes after it answers or after 15 seconds.

- The list stays in memory. Arch reads it on the first committed Google service page of a Persona in each run, whether or not its address names an account, as a document or a tab restored at launch, since the account bar shows only once a signed-in account is known; and when the account tab's list opens, when the Google Accounts screen in Settings shows, for each Persona that has used a Google account and has no list yet, and on Refresh. After the Persona's cookies change, it reads the list again on the next committed Google service page. Chromium refreshes after its `SAPISID` cookie changes (`GaiaCookieManagerService::OnCookieChange`). Arch's engines report a change without its name, so any cookie change marks the list stale.
- `ListAccounts` is an undocumented web endpoint, not a system or engine private API, so it has no `flags://` entry. If the response cannot be read, the list shows the account numbers that the Persona's pages named and its current one, without emails, and keeping the account still works.

## Interface

- **Account bar:** on a Google service page (any Google page the rule covers), a bar sits inside the page at the top center, in each pane of a split view, with no part over the frame's edge. It has three looks (`GoogleAccountTabModel`):
  - **Handle**, at rest: a blurred dash inside the page, just below the frame's top edge.
  - **Bar**: a bar like the find bar and the page zoom indicator, 40 points high with 14-point corners, holding Google's mark in a white circle (the user's artwork, `Resources/GoogleLogo.svg`), a caption over its email, Switched Account when the account rule moved the navigation or a service page followed one in another account and Google Account otherwise, its email (or "Account N" before the list is read), and a chevron, 6 points below the frame's top edge where the handle sits. The handle grows into it for two seconds, then shrinks back, when a tab's page commits a service page and the page before it was not a service page of the same account, when Arch's account rule moved the navigation (the commit after a rewrite in `Tab`), and when the account changed, from the list or Google's own switcher. Another page of the same account leaves the handle alone. A service page that a tab shows without a commit of its own, as a page taken from Peek, counts as opening when its pane first shows it. The pointer over the handle grows it too, and it shrinks back 0.4 seconds after the pointer leaves.
  - **List**: a click on the handle or the tab opens the Persona's accounts below the tab, centered, on a card's surface: each account's email beside Google's mark, why it cannot be used if so, the current one checked in the text's color and on the row selection fill. Opening the list reads the accounts again unless they were read in the last 30 seconds with no cookie change since. Choosing one reopens the page under that account and makes it the Persona's current one. A `/u/N/` page goes to the service's start page for that account, since a message or folder belongs to one account; a page with `authuser` keeps its address. Escape, a click outside, a second click on the tab, or a choice closes the list back to the handle.
  - Hidden: while a prompt card, the tab-in-use banner, an internal page, the preview panel, or a region capture is over the pane, and in page fullscreen. It comes back as the handle. It shows only once the Persona's account list names a signed-in account, or could not be read: a service page whose list is not read yet reads it, and while it loads, or when it lists no account or only signed-out ones, the tab stays away, so it never shows and then vanishes.
  - Surface: the handle, the bar, and the list are one surface in the window's own background, the sidebar's material under the space's tint (`SpaceBackgroundView`), with a close shadow under the bar and a card's under the opened list. Its label, chevron, and rows draw in the plain mark the design system's rule picks on that background (`ContrastForeground.tone(on:)`: white where its OKLab lightness is under 0.7, black otherwise), and its secondary text in that appearance. The handle is one blurred dash (an ultra-thin material capsule, 36 by 5 points, with a faint tint of the label color so it stays in view on a white page) inside the page, 6 points below its top edge, with no edge or shadow. The dash itself grows into the bar: it widens and grows down to the label's size with its top edge in place, its round ends turn into the bar's corners and its fill into the window's background, and what it holds is drawn at its full size and scaled from the top edge by as much as the surface has grown, in the same motion, so nothing slides or arrives on its own. Opening the list grows the same surface on down from the bar into a card as wide as the list, keeping the bar's corners. Opened, it is a card: its title, Google Account, takes the bar's row as the bar's label leaves, and the account rows and the note follow below it, showing as the surface reaches them. Closing it and shrinking back run the same way in reverse. The agents indicator shares this surface and its rows (`PageBarSurface`, `PageBarRowStyle`). In the pane under the agents indicator, the bar and the list keep clear of the indicator at both sides, so they stay centered and never overlap it.
  - Clicks and scrolls outside the tab and the open list reach the page (`PageHangingLayer`). The pointer stays an arrow over the handle and the room around it, the tab, and the list, whatever the page under them would show (`ArrowCursorArea`). The tab is one button named "Google Account: \<email>"; the list's rows are buttons, the current one selected. With Reduce Motion the tab and the list change without growing or sliding.
  - It shows only while keeping the account is on, in a tab that keeps it, so not in private windows or the Agents Persona. Peek shows no bar: the gap above Peek's card holds its loading indicator at the top center, and a preview's page switches no account; a preview that becomes a tab shows the tab there.
- **Settings ▸ Websites ▸ Google Accounts:** a row on the Websites page ("Keep the account each Persona last used for Google links.") opens this screen, with Back to Websites above its title. It covers every Persona but the Agents Persona, whatever Persona Website Permissions shows: the switch, Keep the Google Account Each Persona Last Used, then, while it is on, one group per Persona with its accounts by index, the current one marked Current, a signed-out one Signed Out, one that needs it Sign In Again (a status, not a button), and a Refresh button; the status line reads Not Read Yet, Reading Accounts…, or No Google Accounts Signed In. With one Persona the group is named Accounts. As elsewhere in Settings, which has no space, a Persona is named alone.

## Checks that need a signed-in profile

These checks were not run, because they need real Google sign-ins:

- That `ListAccounts` answers the GET and the page's POST, and that its body parses.
- That the list's order matches `/u/N/`.
- That the account tab and the rewrite work in Gmail, Drive, Calendar, Docs, and Keep on both engines.
- That each service in the second table keeps a signed-in account in its segment. Those forms come from requests without a sign-in.
- That services read only through the general rule, such as Photos, Gemini, Looker Studio, and Business Profile, honor `authuser` once signed in. Without a sign-in they drop it.
- That a hidden Chromium page can load without a window.
