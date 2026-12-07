# Google Accounts

With several Google accounts signed in, a Google address that names no account opens the first one, account 0. A link from another site or app, or an address the user types, therefore lands on account 0 even while the user works in another account. Arch keeps the account each Persona was using, shows which account each number maps to, and switches accounts from the address pill. Row 78 in `docs/features.md`.

## Per Persona

- Each Persona has its own cookies, so it has its own Google sign-ins and its own current account. A private window and the Agents Persona keep none, and their pages are left as they are.
- The current account is an index: the `N` in `/u/N/` and `authuser=N`. A committed main-frame page of a Google service that names an index makes it current. Choosing an account in Arch's switcher also makes it current.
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

- The list stays in memory. Arch reads it when the account control's list opens, when Settings shows a Persona that has used a Google account, and on Refresh. After the Persona's cookies change, it reads the list again on the next committed Google service page. Chromium refreshes after its `SAPISID` cookie changes (`GaiaCookieManagerService::OnCookieChange`). Arch's engines report a change without its name, so any cookie change marks the list stale.
- `ListAccounts` is an undocumented web endpoint, not a system or engine private API, so it has no `flags://` entry. If the response cannot be read, the list shows the account numbers that the Persona's pages named and its current one, without emails, and keeping the account still works.

## Interface

- **Address pill:** on a Google service page, a compact control shows the first letter of the current account's email, or a person symbol before the list is read. Clicking it opens a popover with the Persona's accounts by index, the current one checked. Choosing one reopens the page under that account and makes it the Persona's current one. A `/u/N/` page goes to the service's start page for that account, since a message or folder belongs to one account; a page with `authuser` keeps its address.
- **Settings ▸ Websites ▸ Google Accounts:** the switch, then each Persona's accounts by index with the current one marked and a Refresh button. As elsewhere in Settings, which has no space, a Persona is named alone.

## Checks that need a signed-in profile

These checks were not run, because they need real Google sign-ins:

- That `ListAccounts` answers the GET and the page's POST, and that its body parses.
- That the list's order matches `/u/N/`.
- That the account control and the rewrite work in Gmail, Drive, Calendar, Docs, and Keep on both engines.
- That a hidden Chromium page can load without a window.
