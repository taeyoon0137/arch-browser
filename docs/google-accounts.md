# Google Accounts

With several Google accounts signed in, a Google address that names no account opens the first one, account 0. A link from another site or app, or an address the user types, therefore lands on account 0 even while the user works in another account. Arch keeps the account each Persona was using, shows which account each number maps to, and switches accounts from a tab that hangs from the top of the page. Row 78 in `docs/features.md`.

## Per Persona

- Each Persona has its own cookies, so it has its own Google sign-ins and its own current account. A private window and the Agents Persona keep none, and their pages are left as they are.
- The current account is an index: the `N` in `/u/N/` and `authuser=N`. A committed main-frame page of a Google service that names an index makes it current. Choosing an account in the account tab's list also makes it current.
- `google-accounts.json` in Arch's data folder keeps each Persona's index. Sync does not carry it. Deleting a Persona removes its entry at the next launch, along with the Persona's other data.
- Settings ▸ Websites ▸ Google Accounts has the switch that turns the feature off (`GoogleAccounts.keepsAccount` in the app's defaults; on by default).

## Addresses

`GoogleAccountAddress` handles only the forms that Chromium's own source names:

| Service | Form | Chromium source |
|---|---|---|
| `mail.google.com` | `/mail/u/N/…` | `chrome/common/url_constants.h` |
| `drive.google.com` | `/drive/u/N/…` | `chrome/browser/ash/file_manager/file_manager_string_util.cc` |
| `calendar.google.com` | `/calendar/u/N/…` | `chrome/browser/ui/omnibox/omnibox_pedal_implementations.cc` |
| `docs.google.com` | `/document/u/N/`, `/spreadsheets/u/N/`, `/presentation/u/N/`, `/forms/u/N/` | the same file |
| `keep.google.com` | `/u/N/` | the same file |
| any of these | `authuser=N` | `chrome/browser/ui/lens/lens_overlay_query_controller.cc`, whose comment calls `authuser=0` "the default (first) signed-in user in the cookie jar" |

- Mail, Drive, and Calendar take the segment on any page under their prefix. Docs and Keep take it only on the start pages that Chromium names, so a document such as `/document/d/…/edit` takes `authuser=N`. An address that already has a segment keeps its form.
- Every other host is left alone. These include `accounts.google.com` with its sign-in, account chooser, OAuth, and consent pages, `www.google.com`, and `myaccount.google.com`.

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

- The list stays in memory. Arch reads it when the account tab's list opens, when Settings shows a Persona that has used a Google account, and on Refresh. After the Persona's cookies change, it reads the list again on the next committed Google service page. Chromium refreshes after its `SAPISID` cookie changes (`GaiaCookieManagerService::OnCookieChange`). Arch's engines report a change without its name, so any cookie change marks the list stale.
- `ListAccounts` is an undocumented web endpoint, not a system or engine private API, so it has no `flags://` entry. If the response cannot be read, the list shows the account numbers that the Persona's pages named and its current one, without emails, and keeping the account still works.

## Interface

- **Account pill:** on a Google service page, a pill sits inside the page at the top center, in each pane of a split view, with no part over the frame's edge. It has three looks (`GoogleAccountTabModel`):
  - **Handle**, at rest: a blurred dash inside the page, just below the frame's top edge.
  - **Pill**: the account's number in SF Mono in a circle of the current space's tint (the number in the tint's hue and saturation, its brightness moved only as far as a 5:1 contrast with the circle needs, or black or white where no brightness reaches it; `ContrastForeground`), its email (or "Account N" before the list is read), and a chevron, 28 points high, 6 points below the frame's top edge where the handle sits. The handle grows into it for two seconds, then shrinks back, when a tab's page commits a service page and the page before it was not a service page of the same account, when Arch's account rule moved the navigation (the commit after a rewrite in `Tab`), and when the account changed, from the list or Google's own switcher. Another page of the same account leaves the handle alone. A service page that a tab shows without a commit of its own, as a page taken from Peek, counts as opening when its pane first shows it. The pointer over the handle grows it too, and it shrinks back 0.4 seconds after the pointer leaves.
  - **List**: a click on the handle or the tab opens the Persona's accounts below the tab, centered, on a card's surface: each account's number and email, why it cannot be used if so, the current one checked in the space's tint and on the row selection fill. Opening the list reads the accounts again unless they were read in the last 30 seconds with no cookie change since. Choosing one reopens the page under that account and makes it the Persona's current one. A `/u/N/` page goes to the service's start page for that account, since a message or folder belongs to one account; a page with `authuser` keeps its address. Escape, a click outside, a second click on the tab, or a choice closes the list back to the handle.
  - Hidden: while a prompt card, the tab-in-use banner, an internal page, the preview panel, or a region capture is over the pane, and in page fullscreen. It comes back as the handle. It shows only once the Persona's account list names a signed-in account, or could not be read: a service page whose list is not read yet reads it, and while it loads, or when it lists no account or only signed-out ones, the tab stays away, so it never shows and then vanishes.
  - Surface: the pill and the list use a prompt card's (`PromptSurface`); the pill's is a capsule with a lower lift, so its shadow stays close to it rather than spreading as a card's does. The handle is one blurred dash (an ultra-thin material capsule, 36 by 5 points, with a faint tint of the label color so it stays in view on a white page) inside the page, 6 points below its top edge, with no edge or shadow.
  - Clicks and scrolls outside the tab and the open list reach the page (`PageHangingLayer`). The tab is one button named "Google Account: \<email>"; the list's rows are buttons, the current one selected. With Reduce Motion the tab and the list change without growing or sliding.
  - It shows only while keeping the account is on, in a tab that keeps it, so not in private windows or the Agents Persona. Peek shows no pill: the gap above Peek's card holds its loading indicator at the top center, and a preview's page switches no account; a preview that becomes a tab shows the tab there.
- **Settings ▸ Websites ▸ Google Accounts:** the switch, then each Persona's accounts by index with the current one marked and a Refresh button. As elsewhere in Settings, which has no space, a Persona is named alone.

## Checks that need a signed-in profile

These checks were not run, because they need real Google sign-ins:

- That `ListAccounts` answers the GET and the page's POST, and that its body parses.
- That the list's order matches `/u/N/`.
- That the account tab and the rewrite work in Gmail, Drive, Calendar, Docs, and Keep on both engines.
- That a hidden Chromium page can load without a window.
