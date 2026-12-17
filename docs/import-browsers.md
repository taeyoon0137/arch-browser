# Importing from other browsers design

## Purpose and scope

- This note describes importing from Chrome, Edge, Dia, Arc, and Safari, row 57 of `docs/features.md`. Queue task I.17 in `docs/plan.md` performs the Checks with the app.
- File ▸ Import from Browser… finds those browsers and their profiles on the Mac, reads their files in place, and adds the user's selections to the session, history store, site search, the destination Persona's cookies and permission answers, and the zoom levels in one step, then starts the Web Store reviews of the checked extensions. File ▸ Import Bookmarks and History… (row 33) remains unchanged for exported files.
- Arch reads the other browsers' files and never writes to them. It reads SQLite databases from copies, as the file import does.
- Passwords, passkeys, cards, and addresses are excluded: Arch stores none and leaves them to the Passwords app and 1Password, which have their own imports.
- Open and unpinned tabs, pinned tabs and tab groups of the session files, windows, reading lists, cookies, site permissions, zoom levels, and extensions from the Web Store are imported where the source keeps them in a format checked below (Open tabs, cookies, and settings). Download history and the home page are not imported, because Arch has no store for them: downloads live in each engine's own list for the run, and Arch has no home page setting.
- `BrowserSource.swift` also lists the folders where native apps install host manifests for other browsers; the password manager design reads these folders (Native messaging hosts).
- No private API is used. One undocumented System Settings link is listed under Open decisions.

## Facts this design relies on

Checked on 2026-10-25 on macOS 27.2 with Chrome 155.0.8059.85, Arc 1.170.0, and Safari 27.2, and against the Chromium source of the pinned CEF branch. Only structure was read: key paths, table and column names, value types, and which kinds of rows exist. Dia was not checked.

### Chromium-family profiles

- Data folders: `~/Library/Application Support/Google/Chrome` for Chrome and `~/Library/Application Support/Arc/User Data` for Arc. Profile folders are `Default` and `Profile <n>`.
- `Local State` (JSON) lists the profiles under `profile.info_cache.<folder>`, each with `name` (string) and account fields. `profile.profiles_order` (array) orders them, and `profile.last_used` (string) names the last one used. Chrome's file has no `last_used`; Chromium then uses `Default` (`ProfileManager::GetLastUsedProfileBaseName`).
- `Bookmarks` (JSON) has `roots.bookmark_bar`, `roots.other`, and `roots.synced`, each a `folder` node, plus `version` (1), `checksum`, and `sync_metadata`. Nodes have `type` (`url` or `folder`), `name`, `url`, `children`, `id`, `guid`, `date_added` (string), `date_last_used`, `date_modified`, and `meta_info`. Arc's profiles have no `Bookmarks` file.
- Chromium also keeps bookmarks saved to the signed-in account without sync in `AccountBookmarks`, in the same format, and can write encrypted copies of both files (`EncryptedBookmarks2` and `EncryptedAccountBookmarks2`) with the browser's key in the Keychain. The encryption feature's default stage in that source still writes the clear files; a later stage writes only the encrypted ones and deletes the clear ones. The checked Chrome profiles had none of these three files.
- `History` (SQLite, schema version 70) is the format the file import reads: `urls(id, url, title, visit_count, typed_count, last_visit_time, hidden)`, with times in microseconds since 1601.
- `Web Data` (SQLite, schema versions 147 to 158 in the checked profiles) stores search engines in `keywords`: `short_name`, `keyword`, `url` with `{searchTerms}`, `safe_for_autoreplace`, `prepopulate_id`, `starter_pack_id`, `is_active`, `created_by_policy`, `sync_guid`, `usage_count`, `last_visited`, and others. Both browsers had rows of four kinds:

  | Kind | Test |
  |---|---|
  | Built-in engines | `prepopulate_id > 0` |
  | Built-in shortcuts with non-web templates | `starter_pack_id > 0` |
  | Engines offered by sites but never used as shortcuts | `safe_for_autoreplace = 1`, `is_active = 0` |
  | Shortcuts the user created or edited | `safe_for_autoreplace = 0`, both IDs 0 |

  `is_active` is 0 when unspecified, 1 when active, and 2 when the user deactivated the shortcut (Chromium's `TemplateURLData::ActiveStatus`). Some templates use placeholders other than `{searchTerms}`, such as `{google:baseURL}` and `{inputEncoding}`.
- `Preferences` (JSON): `default_search_provider.guid` names the default engine's `keywords.sync_guid`. It is empty in Chrome, which then uses its built-in default. Arc also copies the default engine to `default_search_provider_data.mirrored_template_url_data`. `homepage`, `homepage_is_newtabpage`, and `session.startup_urls` are absent in both browsers. Arc keeps `partition.per_host_zoom_levels.x.<host>` with `zoom_level` and `last_modified`. On macOS, `Secure Preferences` holds only signatures for these values (`protection.macs`).
- Chrome keeps open and pinned tabs and tab groups in binary `Sessions/Session_<n>` and `Tabs_<n>` files. Its `pinned_tabs` preference is an empty array. Open tabs, cookies, and settings below describes the session files.

### Arc's sidebar

- `~/Library/Application Support/Arc/StorableSidebar.json` has `version` (1), `sidebar`, `sidebarSyncState`, and `firebaseSyncState`. Only `sidebar` matches the sidebar on screen: the two sync copies list other spaces and items.
- `sidebar.containers` has two elements: `{ "global": {} }` and one with `items`, `spaces`, and `topAppsContainerIDs`.
- `items` and `spaces` are flat arrays alternating ID strings and their objects.
- An item has `id`, `parentID` (null for containers), `childrenIds` in sidebar order, `title` (a folder's name or the user's tab name, often absent), `createdAt`, `originatingDevice`, and `data` with one key:
  - `tab`: `savedURL`, `savedTitle`, `timeLastActiveAt`, `savedMuteStatus`, `referrerID`, `activeTabBeforeCreationID`, and sometimes `customInfo.iconType`.
  - `list`: a folder, sometimes with `customInfo.iconType.icon`.
  - `itemContainer.containerType`: `spaceItems._0` with a space ID, or `topApps._0` with a profile reference.
  - The sync copies also contain `splitView` (`layoutOrientation`) and `welcomeToArc` items.
- A space has `id`, `title`, `containerIDs` (pairs of a label, `pinned` or `unpinned`, followed by that container's ID, in no fixed order; the checked file listed `unpinned` first), `newContainerIDs` (the same pairs with labels as objects such as `{"pinned": {}}`), `profile`, and `customInfo`. `customInfo.windowTheme` holds the theme as colors with `red`, `green`, `blue`, `alpha` (numbers), and `colorSpace` (string): `primaryColorPalette` (`midTone`, `shaded`, `shadedDark`, `tintedLight`), `semanticColorPalette`, and `background`. `customInfo.iconType` holds `icon` (a string from Arc's own icon set, not SF Symbol names), `emoji_v2` (string), or `emoji` (number).
- A profile reference is `{ "default": true }` or `{ "custom": { "_0": { "directoryBasename": …, "machineID": … } } }`. A custom reference's `directoryBasename` names a profile folder in `User Data`. No checked file identifies this Mac's `machineID`.
- `topAppsContainerIDs` alternates a profile reference and the ID of that profile's favorites container.
- Spaces use the default profile or a custom one. Folders sit in pinned containers, and tabs in containers or folders. Arc allows nested folders, which the checked file did not have.

### Safari

- `~/Library/Safari/Bookmarks.plist` (binary) is the WebKit-format file the file import reads. Its root's `Children` holds a `WebBookmarkTypeProxy` for history, `BookmarksBar` (the Favorites bar), `BookmarksMenu`, `com.apple.ReadingList`, the user's folders, and bookmarks outside folders. Leaves have `URLString`, `URIDictionary.title`, and `WebBookmarkUUID`; lists have `Title` and `Children`.
- `~/Library/Safari/History.db` (SQLite in WAL mode) has `history_items(id, url UNIQUE, visit_count, …)` and `history_visits(id, history_item, visit_time, title, load_successful, redirect_source, redirect_destination, synthesized, …)`. `visit_time` is a real number of seconds since 2001-01-01. Some visits have no title, failed to load, or redirected elsewhere.
- No `~/Library/Safari/Profiles` folder exists, so the location of Safari's non-default profiles is unknown. The import reads the default profile.

### Permissions

- A probe app launched through `open` without Full Disk Access failed to read `~/Library/Safari` in under 30 ms: listing the folder and `Data(contentsOf:)` failed with `NSCocoaErrorDomain` 257, and `FileHandle(forReadingFrom:)` with 513. Each had the underlying POSIX error 1 (`EPERM`). `fileExists(atPath:)` returned true and `isReadableFile(atPath:)` false. The system log of that run shows `tccd` denying the service `kTCCServiceSystemPolicyAllFiles`, which is Full Disk Access.
- Chrome's `Local State`, `Bookmarks`, `History`, and `Web Data` failed the same way, but under another service. After checking Full Disk Access, `sandboxd` checked `kTCCServiceSystemPolicyAppDataDetailed` for Chrome's bundle identifier, and `tccd` recorded a denial without prompting. macOS thus protects Chrome's folder as another app's data. Full Disk Access probably opens it, since `sandboxd` checks that first, but which System Settings list grants this service, and whether macOS can ask for it, was not confirmed. Arc's `StorableSidebar.json`, `Local State`, and `History` were readable, possibly because macOS does not tie that folder to Arc's bundle (not confirmed).
- No call waited for an answer, so macOS showed no blocking prompt. Whether it showed any notice was not checked on screen.
- A process started from a shell runs with the shell's access. Permission checks use the bundle launched through `open`, as specified in the Build Procedure in `docs/plan.md`.

### Edge

- Checked on 2026-12-03 from file names alone, while the app itself was not installed: `~/Library/Application Support/Microsoft Edge` holds `Local State` and a `Default` profile with `History`, `Preferences`, and `Web Data`, the Chromium-family layout, and `~/Library/Preferences` holds `com.microsoft.edgemac.plist`, the defaults domain of the bundle identifier the definition uses. That profile had no `Bookmarks` file, so reading Edge's bookmarks is not checked. The import reads Edge as it reads Chrome, with the same privacy setting.

### Crest

- Not imported: no app, data folder, or preferences domain for Crest was found on this Mac on 2026-12-03, so its data location and format could not be checked.

### Dia

- Dia was not checked, and no app or data folder for it was found on this Mac on 2026-12-03, and its documentation does not specify its data location. The design assumes `~/Library/Application Support/Dia/User Data` with Chromium-family profiles, like Arc's `User Data`. Unconfirmed: the folder, whether its profiles have a `Bookmarks` file, and whether Dia stores sidebar or pinned tab state outside the profiles. The import reads only Chromium-family files. If it finds none, it omits Dia from the sheet.

## What each source brings

| Source | Item | Arch |
|---|---|---|
| Chrome, Edge, Dia | Bookmarks in the bookmarks bar | Pinned tabs of the destination Persona |
| Chrome, Edge, Dia | The bookmarks bar's folders, other bookmarks, mobile bookmarks | Favorite folders in a space named after the browser in the destination Persona |
| Chrome, Edge, Dia, Arc | History | The history store |
| Chrome, Edge, Dia, Arc | Shortcuts the user created | Site search shortcuts |
| Chrome, Edge, Dia, Arc | Default search engine | The search engine in Settings ▸ Search ▸ Default Search, if Arch offers it |
| Arc | Spaces with their pinned tabs and folders | Spaces of the destination Persona with favorite tabs and folders |
| Arc | Favorites of a profile | Pinned tabs of the destination Persona |
| Safari | Bookmarks in the Favorites bar | Pinned tabs of the destination Persona |
| Safari | The Favorites bar's folders, the bookmarks menu, other folders and bookmarks | Favorite folders in a space named Safari in the destination Persona |
| Safari | History | The history store |
| Chrome, Edge, Dia | Open windows of the current session file | The first window's tabs in the space named after the browser, each later window in a space named "\<browser> Window \<n>": pinned tabs as favorite tabs, other tabs as open tabs, tab groups as folders of open tabs |
| Arc | Each space's unpinned tabs | Open tabs of the same space |
| Safari | Each open window's tabs outside named tab groups, the pinned tabs, and the named tab groups | Open tabs as for Chrome; the pinned tabs and named tab groups with the first window |
| Chrome, Edge, Dia, Arc | Reading list | A favorite folder named Reading List in the space named after the browser |
| Safari | Reading list in `Bookmarks.plist` | The same |
| Chrome, Edge, Arc | Cookies | The destination Persona's cookie store |
| Safari | Cookies | The same |
| Chrome, Edge, Dia, Arc | Site permissions for one origin | The destination Persona's permission answers |
| Chrome, Edge, Dia, Arc | Zoom levels by host | Arch's zoom by host, for all Personas |
| Chrome, Edge, Dia, Arc | Extensions from the Web Store | Web Store installs in the destination Persona, each through its review |

- Each Chromium-family profile and each Arc profile has one row in the sheet with its own destination Persona. Safari has one row.
- Only web addresses are imported, following `ImportedFile.webURL`. Titles fall back to the host.
- A Chromium-family profile's bookmarks come from `Bookmarks`, then `AccountBookmarks`, each root of the second following the same root of the first; an address in both appears once.
- Open tabs: tab groups become folders of open tabs, which the sidebar places above the space's open tabs outside folders. The tabs keep their order within each group, and the tabs outside groups keep theirs.
- Pinned tabs have no folders, so only bookmarks directly in the bars become pinned tabs, in bar order; the bars' folders go to the space.
- The import keeps folders flat, though Arch's folders nest (`docs/bookmarks.md`, bookmark rule 6). The record below finds a folder by its source ID, but merging by name, used when the record finds none, compares the joined name, which keeps source folders of the same name in different places apart. Each source folder directly containing bookmarks becomes one favorite folder named by its path, joined with " ▸ " as Arch writes a path, since " / " reads as a Persona and a space. A path in a bar starts below the bar, such as "Work ▸ Docs". A path in any other root starts with the root's name, such as "Other Bookmarks ▸ Recipes", so folders of different roots stay apart; Safari's top level counts as a root named Bookmarks. Bookmarks directly under a root other than a bar go into a folder named after it: Other Bookmarks, Mobile Bookmarks, Bookmarks Menu, or Bookmarks. A folder without a name counts as Untitled Folder in paths. Empty folders are skipped.
- Arc spaces:
  - The name is the space's `title`. A space without one gets the next free "Space \<n>" name, as new spaces do; the record under Duplicates brings later imports back to that space.
  - The tint is the `SpaceTint` whose system color's hue is nearest to `primaryColorPalette.midTone`, or gray when that color's saturation is below 20%. A space without a theme takes the next tint of the rotation, as new spaces do.
  - The default symbol is used because Arc's icon names and emoji have no SF Symbol counterpart.
  - The containers are found by their labels, not by position: in `containerIDs`, or in `newContainerIDs` when `containerIDs` names no pinned container. The pinned container's tabs become favorite tabs, and its folders favorite folders, in sidebar order. A tab's `title` becomes the tab's name (`customTitle`). Nested folders follow the path rule above, and a split view's tabs become separate favorite tabs.
  - The unpinned container's tabs come in as the space's open tabs, read like the pinned container: its folders become tab groups' folders and a split view's tabs separate tabs. Arc archives these tabs on its own after a while, so the import brings those still there.
  - A space with no favorite tabs or folders to bring is not created (see Spaces under Duplicates).
- Arc favorites: each profile reference's `topApps` container supplies that profile's pinned tabs, titled with the item's `title` or `savedTitle` as a fallback.
- A space or favorites container whose profile reference names a folder missing from `User Data`, such as a profile from another Mac through Arc's sync, gets its own row named after that folder. It supplies only sidebar items. Since Arch cannot tell this Mac's `machineID`, a reference from another Mac whose folder name matches a local profile folder joins that profile's row.
- History, Chromium-family: the existing `HistoryDatabase`. Safari: one entry per `history_items` row with at least one visit that loaded (`load_successful = 1`) and did not redirect (`redirect_destination IS NULL`). It uses the item's `visit_count`, the latest such visit as the last visit, and that visit's non-empty title. History belongs to no Persona.
- Site search: rows with `safe_for_autoreplace = 0`, `prepopulate_id = 0`, `starter_pack_id = 0`, `created_by_policy = 0`, and `is_active` other than 2, so shortcuts the user deactivated stay out. `{searchTerms}` becomes `%s` and `{inputEncoding}` becomes `UTF-8`. A row with any other placeholder, a keyword with a space, or a template that is not a web address is skipped and counted. `short_name` becomes the name.
- Default search engine: the `keywords` row that `default_search_provider.guid` names, or Arc's mirrored copy. Arch's three engines are recognized by `prepopulate_id` (Google 1, Bing 3, DuckDuckGo 92; to check against the Chromium source when building) or by the template's host. An empty `guid` gives no choice. The sheet offers the engine of each browser's last used profile (`profile.last_used`, or `Default` without it), unchecked, when it differs from Arch's.
- Not carried over: the home page, because Arch has no home page setting and none was set in the checked profiles; download history, because Arch keeps no download history of its own.

## Open tabs, cookies, and settings

Checked on 2026-12-03 on this Mac against copies of the files, by structure only (key paths, table and column names, record layouts, counts), and against the Chromium source of the pinned CEF branch where named.

### Support by source

| Item | Chrome, Edge | Dia | Arc | Safari |
|---|---|---|---|---|
| Open tabs | Yes, session file | Yes, session file (not checked) | Yes, sidebar file | Yes, tabs database |
| Pinned tabs and tab groups of open windows | Yes, session file | Yes (not checked) | Pinned tabs are already Spaces | Yes, pinned list and named tab groups |
| Windows | Yes, one space each | Yes (not checked) | No: Arc keeps tabs by space | Yes, one space each |
| Reading list | Yes | Yes (not checked) | Yes | Yes |
| Cookies | Yes | No: Keychain item not known | Yes | Yes |
| Site permissions | Yes | Yes (not checked) | Yes | No: format not checked |
| Zoom levels | Yes | Yes (not checked) | Yes | No: format not checked |
| Extensions | Web Store ones | Web Store ones (not checked) | Web Store ones | No: Safari extensions are apps |
| Download history | No: Arch has no store | No | No | No |
| Home page | No: Arch has no setting | No | No | No |
| Passwords, passkeys, cards, addresses | No: left to the Passwords app and 1Password | No | No | No |

### Session files

- A Chromium-format profile keeps its session in `Sessions/Session_<n>` (windows and tabs) and `Tabs_<n>`; the reader takes the `Session_<n>` with the largest number. The file is SNSS: the signature `SNSS`, a 32-bit little-endian version 3, then records of a 16-bit size, a one-byte command ID, and the command's contents, either a fixed structure or a pickle (`components/sessions/core/session_service_commands.cc`, `base/pickle.cc`).
- The reader replays the commands in order: 0 tab's window, 2 tab's index, 5, 11, and 24 navigation pruning, 6 a navigation entry, 7 the selected entry, 9 window type, 12 pinned state, 16 tab closed, 17 window closed, 25 tab group, and 27 group metadata with the title. 255, the end of the initial state, and unknown IDs are skipped, since Edge's files hold IDs 44 and 132 that Chromium lacks. A known command with the wrong size or a cut-off record ends the replay, and what came before it stays. Only normal windows come in.
- Chrome's and Arc's profiles also had `Sessions_Encrypted` files of version 5, whose records the browser's key encrypts; they were written at the same moments as the plain files, which the reader uses. Version 5 is not read. The checked files had no pinned tabs or tab groups, so those are covered by the synthetic tests only.
- Session tab IDs change at each launch, so open tabs from a session file carry no ID and addresses decide on a later import. A tab group keeps its token as its ID.

### Safari's tabs

- `~/Library/Containers/com.apple.Safari/Data/Library/Safari/SafariTabs.db` (SQLite) has `bookmarks` with lists (`type` 1) and tabs (`type` 0), each with `parent`, `order_index`, `external_uuid`, `title`, `url`, `hidden`, `deleted`, and `subtype`, and `windows` with `local_tab_group_id`, `private_tab_group_id`, and `date_closed`. Each open window's `local_tab_group_id` names the list of its tabs outside named groups. The named tab groups are the visible top-level lists of `subtype` 0, beside the profile (`subtype` 2), the hidden lists `pinned`, `privatePinned`, `recentlyClosed`, and `Windows`, and each group's own pinned list (`subtype` 1).
- The import reads each open window's list, the hidden `pinned` list as pinned tabs, and the named groups as tab groups, with the first window. The private group and closed windows stay out. The checked file's `pinned` list was empty, and only the default profile's groups were seen, so the import reads groups at the top level only.

### Reading lists

- Chromium-format: `Sync Data/LevelDB` in the profile, a LevelDB that the reader copies without its lock and reads with its own log, table, and Snappy reader. Entries are keys `reading_list-dt-<url>` and, for the account store, `A-reading_list-dt-<url>`, with `ReadingListLocal` protocol buffers (2 title, 3 url, 4 creation time), in creation order (`components/reading_list/core/reading_list_model_storage_impl.cc`). The checked profiles had no entries, so entries are covered by the synthetic tests only.
- Safari: the `com.apple.ReadingList` list of `Bookmarks.plist`, whose leaves are bookmarks with `ReadingList` details.

### Cookies

- Chromium-format: the profile's `Cookies` (SQLite), table `cookies` with `host_key`, `name`, `value` (always empty in the checked files), `encrypted_value`, `path`, `expires_utc` (microseconds since 1601), `has_expires`, `is_secure`, `is_httponly`, and `samesite` (-1, 0, 1, 2). Every encrypted value started with `v10`. The key is PBKDF2-HMAC-SHA1 of the browser's Safe Storage password with the salt `saltysalt` and 1,003 rounds, for AES-128-CBC with an IV of 16 spaces. From `meta` version 24 on, as in Chrome's and Arc's files (Edge's was 23), the decrypted value starts with the SHA-256 digest of `host_key`, which the reader checks and drops. Decryption was checked with synthetic data only, including known answers for the key and both versions computed with OpenSSL (`CookieImportTests`).
- The Safe Storage password is the login keychain's generic password item with service `Chrome Safe Storage` and account `Chrome`, `Microsoft Edge Safe Storage` and `Microsoft Edge`, or `Arc Safe Storage` and `Arc`, as found on this Mac by name only. Dia's item was not found, so Dia's cookies are not offered. Only Import reads it, and only for a browser with a checked Cookies item: finding the browsers and showing the sheet count the cookies without reading the Keychain. Reading it may show the Keychain's own prompt, which the import leaves to macOS; when the Keychain does not give it, the summary says so once. Each browser's item is read once per import, however many of its profiles bring cookies (`CookieJar.Passwords`), and the password stays in memory only until that import's cookies are read. The import's Keychain reads run one at a time (`CookieJar.password(for:)`), so the import never shows two of its prompts side by side; Arch's other Keychain reads, such as AI keys, plugin secrets, and the engine's `Arch Safe Storage`, do not wait for them. The query names the item by service and account and asks for one match.
- Safari: `~/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies`: `cook`, a big-endian page count and sizes, pages with little-endian records whose flags are 0x1 secure, 0x4 HTTP only, and 0x18 the `SameSite` policy, with dates in seconds since 2001. Without Full Disk Access the file is unreadable and the row shows why.
- The cookies go into the destination Persona's store in the default engine, and the Persona's cookie copies carry them to its other engine (`CookieSync`). A cookie whose name, domain, and path the Persona already has stays as it is, so an Arch sign-in is kept. Expired cookies stay out.

### Site permissions and zoom levels

- `Preferences` keeps answers under `profile.content_settings.exceptions.<type>`, keyed by patterns such as `https://example.com:443,*`, with `setting` 1 (allow) or 2 (block) (`CONTENT_SETTING_ALLOW` and `CONTENT_SETTING_BLOCK`). The import reads `media_stream_camera`, `media_stream_mic`, `geolocation`, `notifications`, `clipboard`, and `midi_sysex`, for one origin each; wildcard patterns and other settings stay out. An answer goes in only where the destination Persona has none for that origin and type.
- `partition.per_host_zoom_levels.<partition>.<host>.zoom_level` gives Chromium's level; the factor is 1.2 raised to it (`third_party/blink/common/page/page_zoom.cc`). The checked Arc file's levels gave 0.9, 0.8, and 0.75. Arch keeps one factor per host for all Personas, so the factors go there for hosts that have none.
- Safari keeps per-site settings in `PerSitePreferences.db` and zoom in `PerSiteZoomPreferences.plist`, but the checked files held no camera, microphone, location, or zoom entries, so their formats are not read.

### Extensions

- `Secure Preferences` (and `Preferences` for older profiles) lists extensions under `extensions.settings.<id>` with `location`, `from_webstore`, `was_installed_by_default`, `was_installed_by_oem`, `disable_reasons`, `path`, and `manifest`. The import lists those the user installed (`location` 1, 2, 3, 4, or 6, not installed by default, not apps or themes, and not external ones the user never turned on) and takes those whose `manifest.update_url` is the Web Store's update endpoint, or with none, `from_webstore`. Edge's own store uses another update address and stays out; the row says how many were left out. A profile whose extensions all come from elsewhere still lists the item, with nothing to check, so that the row says so.
- Import starts the Web Store reviews of the checked extensions in the destination Persona one after another once the summary closes (`docs/web-store.md`). An extension whose identifier the Persona already has installed stays out, wherever that copy came from (a store, a file, or a folder with the same identifier), and one that several rows bring opens one review, in the first Persona that brings it, with the other Personas checked under Also Install In (`docs/web-store.md`, Several Personas). A row that brings extensions to the Agents Persona brings none there, since outside programs act in it, and the summary says so; the summary counts the reviews that follow.
- Settings ▸ Extensions keeps the reviews in line. A review the user asks for meanwhile, from a store page or the palette, opens next, and the import's waiting reviews follow it; a review already open, next, or waiting is not asked again. The list shows another Persona only once the open review closes, so a review that just opened stays. A review from the line, with more waiting behind it, has Skip \<n> Remaining, which drops the waiting ones and keeps the open one. Closing the Settings window, which an open review keeps from closing, drops the waiting reviews too; the user installs those from the Web Store later. A deleted Persona's reviews are dropped whether or not Settings is open.

## Personas

- Each row's destination menu lists the current Persona (the last main window's), the other Personas, and, after a separator, New Persona "\<profile name>". The profile name comes from `Local State`, and Safari's row uses "Safari". The menu is disabled while the row is unchecked or none of its items that go to a Persona is checked, since search shortcuts and zoom levels go to every Persona.
- Defaults: the Persona that the record under Duplicates names for the profile, while it exists. Otherwise, a Persona with the profile's name. Otherwise, the browser's first profile in `profiles_order` with something to bring goes to the current Persona, and the others, including rows for missing profile folders, go to new Personas. Repeat imports thus use the same Persona whichever window opens the sheet.
- A new Persona gets the row's imported spaces. If there are none, it gets one space named Personal, as New Persona does, so every Persona has a space.
- Several rows may share a destination; they merge into it in row order.
- A Persona created by the import starts with empty storage except for the cookies the row brings.
- A destination Persona deleted while the sheet is open becomes a new Persona with the row's profile name.

## Duplicates

Importing the same source again adds only what is not there yet. Names and addresses alone cannot identify previous imports: a favorite tab's current address follows its page, and the saved page it keeps (III.16) changes when the user sets another (`docs/bookmarks.md`, bookmark rule 2); an untitled Arc space gets a new "Space \<n>" name each time; and a source item's address changes as the user keeps using the other browser. The import therefore keeps a record.

- The record, `imports.json` in the app's Application Support folder, keeps each source profile's last destination Persona and, for each destination Persona, the Arch IDs created from each source ID. A source profile is identified by the source's identifier and the profile folder. The mappings are spaces from Arc space `id`s, the bookmarks space from the profile, favorite folders from folder IDs, and pinned tabs and favorite tabs from item IDs. A space or folder that an imported one merged into counts as made from it; a pinned tab or favorite tab skipped for its address does not. Folder and item IDs are Chromium's `guid`, Arc's item `id`, and Safari's `WebBookmarkUUID`. `session.json` gains nothing.
- A recorded Arch item counts only while it exists in that Persona, so an item the user removed, or one the session did not save before Arch quit unexpectedly, imports again. Each import writes the record once after applying, omitting IDs of missing items or Personas and entries left with neither their last Persona nor any IDs.
- Without an entry, as on a first import or after `imports.json` is deleted or stops decoding, names and addresses decide, as below. A file that does not decode moves to `imports.unreadable.json` at the first write, as `site-search.json` does, so the IDs it holds are not overwritten.
- Pinned tabs: an item whose recorded pinned tab exists is skipped, and so is an address already among the destination Persona's pinned tabs (`addFavorites(_:in:)`).
- Spaces: an imported space merges into its recorded space, or else into a space with the same name in the destination Persona. The bookmarks space named after the browser merges the same way. As with folders, a space is created only when a favorite tab or folder goes into it, so a recorded space that the user deleted, whose tabs and folders moved to another space, does not come back empty.
- Folders: an imported folder merges into its recorded folder, or else into a favorite folder with the same name in that space. A folder with nothing left to add is not created.
- Open tabs: an item whose recorded tab exists in the Persona is skipped, and so is an address already among the space's tabs, pinned or not. Tab groups merge into their recorded folder or a folder of open tabs with the same name in the space, as favorite folders do. A window after the first is recorded as `window-<n>` among the spaces. A window's place changes when the user closes an earlier window, so a later import can map a window to another window's space; so for every window an address already open in any space that windows went to (the space named after the browser and each `window-<n>` space) is skipped, and two windows with the same address bring it once. Pinned tabs there count only when an import brought them as open tabs and the user pinned them since, so the bookmark folders' favorite tabs in the space named after the browser do not hold back a window's tabs. Without `imports.json`, or after it became unreadable, no space is known to be a window's: each window's tabs are then compared with its own space only, and a tab the user pinned counts as a pinned one, so a window that moved can bring tabs again. A window that the user moved up keeps its tabs in their old space, and new tabs from it go to the space its new place names. The record keeps open tabs under `openTabs`, a tab without a source ID, as a session file's, under `address:<space>:<url>` with the browser's space ID, `bookmarks`, or `window-<n>`; an `imports.json` written before has none.
- Favorite tabs: an item whose recorded tab exists is skipped, and so is an address already favorited in the space, inside or outside a folder: a favorite tab's current address or its saved page (III.16). Each favorite tab the import opens is saved at its imported address and title.
- Site search: a keyword already in use, compared as `SiteSearchStore.isKeywordInUse` does, is skipped, so the first profile's shortcut wins.
- History: `HistoryStore.importEntries(_:into:completion:)` merges by address within the row's destination Persona, which a row that brings only history makes when its destination is a new Persona. It applies an update only when it changes the page, so a second import changes no page, and it counts each address once.

## Interface

- File ▸ Import from Browser… sits above Import Bookmarks and History…. It follows the same rules: one import at a time, a main window opens when none is open, and the item is disabled while the window shows a sheet.
- File ▸ Import from Browser…, onboarding's import step, and Settings ▸ General ▸ Import ▸ Import from Browser… start the same import, one at a time; Settings ▸ General ▸ Import also offers Choose Files…, the file import of File ▸ Import Bookmarks and History…. The sheet attaches to the window that started it: the last main window, onboarding's window, or the Settings window. Onboarding and Settings show the import's step with Cancel under their button while it runs, and its outcome once it ends (`BrowserImportStatus`).
- A sheet on the last main window shows "Looking for browsers…" while a background queue finds the sources and reads their data. The sheet shows each item's full count, except that Spaces counts only spaces with favorite tabs or folders, since no other space is created; the summary reports additions after skipping duplicates.
- One section per browser found, with the app's icon from `NSWorkspace` by bundle identifier, or a globe symbol in the same 18-point box when the app is not installed, then one row per profile:
  - A checkbox and the profile's name, with a destination menu (see Personas).
  - A checkbox per item with its count: Pinned Tabs (12), Spaces (3) with 24 favorite tabs, Bookmark Folders (6) with 40 bookmarks, Open Tabs (9), Reading List (4), History (5,210 pages), Search Shortcuts (3), Cookies (310), Site Permissions (2), Zoom Levels (5), Extensions from the Web Store (6). Missing items are hidden. Unreadable items show the reason and are unchecked and disabled.
  - Spaces and Bookmark Folders show how many favorite tabs they contain. Readable items start checked, except Cookies, whose reading may show the Keychain's prompt, and Extensions, each of which opens a review. An imported favorite or open tab loads its page when a window first selects it.
  - Search Shortcuts says that they apply to every Persona. History goes to the row's destination Persona.
- Below the browsers, a Search Engine section, labeled as theirs are, offers each engine that a browser offers (see What each source brings) once, with the browsers that offer it, unchecked. One engine is a checkbox, "Use \<engine> as the search engine, as in \<browsers>". Two engines, the most there can be since Arch never offers its own, are radio buttons: "Keep \<Arch's engine>", selected, then "Use \<engine>, as in \<browsers>" for each. The browsers' names are listed with "and".
- A browser whose files macOS blocks Arch from reading shows "Arch needs \<setting> to read \<browser>'s bookmarks and history." Each source's definition names the setting and its pane in Privacy & Security: Full Disk Access for Safari, and for Chrome the setting that check 1 under Checks with the app finds, using Full Disk Access until then. The section has:
  - Open System Settings, which opens that pane. When Arch becomes active again, the sheet reads that browser again.
  - Choose Exported File…, which closes the sheet and opens the file import's panel for a bookmarks file exported by the browser.
- No browser found: "No other browsers were found on this Mac." with Choose Exported File… and Close.
- Import is enabled while any item is checked. Cancel closes the sheet without changes.
- After import, once the cookies and the history pages are in, a window card summarizes the results with one line per kind, as the file import does: Personas created, spaces and favorite tabs added, pinned tabs added and already present, open tabs added, history pages added or changed, search shortcuts added and skipped, the search engine, cookies, site permissions, and zoom levels added, the extensions whose reviews follow, and unreadable items in checked rows, with each reason listed once. A row with no item checked and a browser whose profiles cannot be read bring nothing, so the summary omits what the sheet already showed for them. When nothing was imported, the title says so and the card says that everything checked was already in Arch.

## Applying the import

- Data is read once, off the main thread, before the sheet shows its rows. The sheet keeps the result, so Import does not reread it.
- Import runs on the main thread in one turn of the run loop. It calls `BrowserSession.addImport(_:to:record:)` for each checked row that brings anything to a Persona, in order, with the row's permission answers (`importPermissionAnswers(_:into:)`), then `SiteSearchStore.add(_:)` once with every row's shortcuts and `importZoomFactors(_:)` with the zoom levels. It then applies the search engine and writes the record if a row went to a Persona. Each row's cookies are then read off the main thread, since the Keychain may ask, and go in through `importCookies(_:into:completion:)`. It then calls `HistoryStore.importEntries` with each row's history, into the Persona the record names for the row's profile, one row after another. Once the last one's last batch commits, the history import tells the summary how many pages it added or changed. `BrowserImportFinish` runs these steps so that each ends: a cookie store that does not answer within 30 seconds counts as a failure, a jar that cannot be read adds its reason once, and Cancel stops before the next step, after which the summary says the import stopped and no Web Store review starts. `ImportController` publishes the import's state (`BrowserImportState`): the sheet open, each step after Import, and the outcome, which onboarding's import step shows. A row that brings only search shortcuts goes to no Persona, so it creates none; a row that brings only history to New Persona creates that Persona, with a space named Personal. The session saves once after the turn through its usual debounce.
- `addImport` first computes a `SidebarImport.Plan`, a value that resolves the destination and duplicates against the row's record entry and the session's Personas, spaces, folders, pinned tabs, and favorite tabs. It applies the plan by adding the Persona, spaces, folders, and pinned tabs, and storing each favorite tab with the default engine for its first selection. It then puts the row's entry, with the Arch IDs it created, into the record it takes `inout`, removes missing items' IDs from every entry, and returns the counts. The plan is pure, so tests check it without engines.
- Each favorite tab joins without its page, and hooks get no `tabOpened` for it. Its first load is the user's, as a closed favorite tab's is: it counts as a visit, Tab Names may name it (`docs/ai.md`), and a bookmark whose address turns out to be a file downloads the file and keeps its row.
- `session.json` needs no additions: imported items are ordinary Personas, spaces, folders, tabs, and pinned tabs, and the record is a separate file.
- There is no undo. ⌘Z reopens closed tabs, and the import touches three stores whose merges cannot be reversed exactly; history, for example, keeps the larger visit count. Instead, the step is well defined: everything is read before anything changes, a row's items arrive together, and importing again adds only what is not there yet. Deleting a Persona the import created removes its spaces, folders, tabs, and pinned tabs; the history pages, search shortcuts, and search engine choice belong to the whole app and stay.
- Imported favorites and open tabs start without a renderer, as restored tabs do. The app retains their addresses, names, folders and engine choice until first selection. Restoring the session also leaves unselected favorites unloaded.

## Errors and permissions

- Detection per source: omit sources with no data folder. Arch checks the key file (`Local State`, `StorableSidebar.json`, or `Bookmarks.plist`) and each item's file with `access(2)`, which opens nothing, so detection triggers nothing; `isReadableFile(atPath:)` would hide the error. `EPERM` means macOS privacy protection blocks the file, and the browser's section asks for the source's setting (see Interface); a read that fails with `EPERM` counts the same. `EACCES` means the file's owner or permissions block it, which no privacy setting changes, so the item, or the whole row for a key file, shows "Arch does not have permission to read \<file>." and stays disabled.
- If a file is missing, its item is omitted. If a file does not parse, a database copy does not open or cannot be read to its last row, or a table lacks the expected columns, the item is marked unreadable with the file's name, so a partial table never passes for a complete one. The profile's other items still import. A Chromium-family profile with only encrypted bookmark files shows Pinned Tabs and Bookmark Folders as unreadable, since their key belongs to the browser. A `Local State` that does not parse or lacks `profile.info_cache` makes the browser's profiles unreadable; without the file, `Default` stands alone.
- A running browser may lock its databases; copying them with their `-wal` and `-journal` files handles this, as `DatabaseCopy` does. The files are copied one after another, so a write in between could pair the database with a log from another moment. The copy is repeated while any file's size or modification time changes during it; after three such copies, the database is unreadable. A database behind a symbolic link is copied from its target, with the files beside the target, since a copied link would let SQLite open and write the browser's own file. Each copy goes into a new folder in the user's temporary folder, which only the user can open, and is deleted once read. The whole file is copied, including tables Arch does not read, such as `Web Data`'s autofill entries and addresses, so a copy exists only while its rows are read. Each import first deletes copies left by an earlier import when Arch quit while reading.
- Unknown `StorableSidebar.json` versions are still read; unknown item kinds are skipped. Without a container holding `items` and `spaces`, or when no space names a pinned container, Arc's sidebar items are unreadable, but its profiles still offer history and search shortcuts.
- macOS records a privacy grant such as Full Disk Access with the app's code signature requirement, so a bundle signed with the stable identity should keep it across rebuilds (not checked). Whether a grant applies to the running app or only after relaunch was not checked. The sheet reads again on activation; if access is still denied, it says to quit and reopen Arch.

## Native messaging hosts

- `BrowserSource.nativeMessagingHostFolders` lists the folders where native app vendors install host manifests for other browsers, in this order. `NativeMessagingHostLinks` reads them without changing them and links their manifests into Arch's own folder (`docs/password-managers.md`, Host discovery). The import does not use the list.
  1. `/Library/Google/Chrome/NativeMessagingHosts`
  2. `/Library/Application Support/Chromium/NativeMessagingHosts`
  3. `/Library/Microsoft/Edge/NativeMessagingHosts`
  4. `~/Library/Application Support/Google/Chrome/NativeMessagingHosts`
  5. `~/Library/Application Support/Chromium/NativeMessagingHosts`
  6. `~/Library/Application Support/Microsoft Edge/NativeMessagingHosts`
  7. `~/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts`
  8. `~/Library/Application Support/Vivaldi/NativeMessagingHosts`
- System folders come first: root owns them, and they are not app data folders. macOS protects Chrome's user folder while Chrome is installed (Permissions), so the other browsers' user folders follow it; vendors install the same manifests there, even for browsers that are not installed.
- On this Mac on 2026-11-13, 1Password's manifest was in the user folders of Chrome, Microsoft Edge with its Beta, Dev, and Canary channels, and Vivaldi, which 1Password created for browsers that are not installed, and Apple's iCloud Passwords manifest was in Chrome's system folder as a link into the system's App cryptex. Chromium's user folder was empty.

## Files

Only `BrowserSource.swift` names browser products in code, as `AGENTS.md` allows. Other code and the tests treat sources as values and read their names, identifiers, and locations from the definitions. No type, case, or function is named after a product; formats are named by engine or file, such as Chromium-format profiles, WebKit-format bookmarks, and the sidebar file.

- `Packages/ARCH/Sources/Import`:
  - New `BrowserSource.swift`: the source definitions (display names, bundle identifiers, and data locations), detection, and the permission check.
  - New `ChromiumProfile.swift`: the profiles from `Local State` and each profile's files.
  - New `SearchKeywords.swift`: `keywords` rows to `SiteSearchShortcut`s and the default engine.
  - New `SidebarFile.swift`: `StorableSidebar.json` to spaces, favorite items, and pinned tabs per profile folder.
  - `BookmarkFile.swift`: bookmark trees for Chromium-format JSON and WebKit-format property lists, split into bar bookmarks and folders by the path rule. The file import's flattened pinned tabs use the same trees in the same order.
  - New `DatabaseCopy.swift`: the copy step, the loop over a query's rows, and `removeLeftovers()`, shared by the history and `Web Data` readers.
  - `HistoryDatabase.swift`: a second query for `history_items` databases.
  - New `ImportedBrowser.swift`: what the sheet shows for each detected browser, read once off the main thread: its profiles, each with its parts (pinned tabs, spaces, bookmark folders, open tabs, reading list, history, search shortcuts, cookies, site permissions, zoom levels, extensions) read or failed, and its last used profile's default engine.
  - `ChromiumSession.swift`, `OpenTabs.swift`, `ChromiumReadingList.swift`, `ChromiumCookies.swift`, `BinaryCookies.swift`, `ImportedSettings.swift`, and `ChromiumExtensions.swift`: the session file, windows as spaces and the WebKit-format tabs database, the reading list's LevelDB, both cookie formats, permissions and zoom levels from `Preferences`, and the extension list.
  - New `BrowserImportSheet.swift`: the SwiftUI sheet and its model (the browsers read, each profile's choices, the engine choice, and the selection Import applies).
  - `ImportController.swift`: `importFromBrowser(in:)` beside `chooseFiles(in:)`, sharing `isImporting`, `canImport(in:)`, and the removal of leftover copies, and `ImportSummary`, the summary lines shared by both imports.
- `Packages/ARCH/Sources/History/HistoryStore.swift`: `importEntries` updates a page only when the import changes it and reports how many pages it added or changed, which the summary shows.
- `Packages/ARCH/Sources/Browsing`:
  - New `SidebarImport.swift`: what a row brings (pinned tabs, spaces with favorite tabs and folders), which the readers produce directly, the destination and its default, the record (`SidebarImport.Record`, which reads and writes `imports.json` and moves one that does not decode to `imports.unreadable.json`), the sidebar values the plan reads, the `Plan`, and the counts it returns.
  - `BrowserSession.swift`: `addImport(_:to:record:)`; `addFavorites(_:in:)` with a Persona parameter, which the file import calls with the current Persona; a Persona created with given spaces.
  - `SiteSearch.swift`: `add(_:)` adds shortcuts accepted by `canSave`, writes the file once, and returns the number added. When the store kept its defaults because its file did not decode, the first write moves that file to `site-search.unreadable.json`, as `session.json` does, so neither the import nor Settings overwrites it.
  - `SpaceTheme.swift`: `SpaceTint.nearest(red:green:blue:)`.
- `Packages/ARCHApp/Sources/Arch/AppDelegate.swift`: the menu item and its validation.
- `Package.swift`: an `ImportTests` test target that depends on `Import`, and on `Browsing` and `History` for the types its tests name, and links `sqlite3`.
- The [plan](plan.md) and [feature index](features.md) track the scope and status of browser import.

## Tests

Every fixture is synthetic and built by the tests: JSON and property lists from literals, SQLite databases with the columns listed above. Tests build their sources as values over temporary folders and name no browser product.

- `ImportTests`:
  - Profiles: a `Local State` with two profiles in `profiles_order` gives their names and folders in order; one without `last_used` marks `Default` as last used; one that does not parse or lacks `info_cache` is unreadable; a folder without `Local State` gives `Default` alone.
  - Bookmark trees: nested folders become path-named folders; folders with the same name in the bar and in another root stay apart; the bar's bookmarks become pinned tabs in order; scripts, files, and internal pages are skipped; the file import's flattened pinned tabs are unchanged.
  - Two bookmark files: a profile with `Bookmarks` and `AccountBookmarks` gives both files' bar bookmarks and folders in that order, with an address in both appearing once; a profile with only encrypted files reports bookmarks unreadable.
  - WebKit-format trees: the Favorites bar, the bookmarks menu, top-level bookmarks, and the reading list, which stays out.
  - Keywords: rows of all four kinds and a deactivated shortcut (`is_active = 2`); only active shortcuts the user created with web templates are imported, `{searchTerms}` and `{inputEncoding}` are replaced, and other placeholders are skipped; the default engine is recognized by `prepopulate_id` and by host, and an empty `guid` gives none.
  - Safari-format history: last visits converted from 2001-based seconds, titles from the latest titled visit, and items whose visits all failed or redirected left out.
  - Database copies: a database behind a symbolic link, with its changes only in the `-wal` beside the target, is read without changing the target's files; a database with a damaged last page is unreadable; a write to the log during a copy makes another copy, and writes during every copy leave the database uncopied.
  - Sidebar file: two spaces on two profile references with themes, `containerIDs` listing `unpinned` before `pinned`, folders, a nested folder, a split view, unpinned tabs, which become the space's open tabs, and non-web addresses; favorites per profile; a reference to a missing folder; an unknown item kind; a file without the container; a space labeled only in `newContainerIDs`; spaces without a pinned container, which make the file unreadable.
  - Detection: a data folder without the key file is not listed; a key file without read permission (mode 000) is reported unreadable for its permissions, not as needing a privacy setting.
  - Browsers read for the sheet: a Chromium-format browser with a sidebar file gives the profiles of `Local State` in order without one that has nothing to bring, then a row for a folder that only the sidebar file names; pinned tabs come from the sidebar file and the bar, spaces leave out one with nothing pinned, and the last used profile gives the default engine. A sidebar file and a `Bookmarks` file that do not parse make the pinned tabs, spaces, and bookmark folders unreadable while history still comes in, and the profile reports each file's failure once. A WebKit-format browser has one row named after it.
  - The sheet's model: readable parts start checked regardless of favorite count; default destinations follow the record, a Persona's name, and the first profile, and a destination Persona deleted while the sheet is open becomes a new Persona; the selection holds only the checked parts of included rows, a row without pinned tabs or spaces goes to no Persona, and the failures name the browser and profile, give each reason once, and leave out rows with nothing checked and browsers whose profiles cannot be read; a browser offers its engine only when it is not Arch's; a browser read again takes its default choices.
  - Open tabs and settings: session files (`ChromiumSessionTests`), the reading list's LevelDB (`ChromiumReadingListTests`), both cookie formats with synthetic encryption (`CookieImportTests`), the extension list, the item a profile with only other extensions keeps, and one install per extension with the Personas it goes to, without those that have it (`ChromiumExtensionsTests`), a WebKit-format tabs database with an unnamed group, the pinned list, a named group, a private group, a deleted tab, and a closed window (`ImportedBrowserTests`), and permission answers, zoom factors, the WebKit-format reading list, windows as spaces, and a row's merged browser space (`ImportedSettingsTests`).
  - Keychain reads and the import's end (`BrowserImportProgressTests`): reading a Chromium-format browser with a Keychain item for its cookies reads no item, since a test process stops at any login keychain call; one import reads a browser's item once for three profiles' cookies; a refused Keychain adds one failure and the history still comes in; a cookie store that never answers still reaches the summary; Cancel stops before the next step and the summary says so. The status line that onboarding and Settings show offers Cancel while the sheet is open or the import runs, keeps Import from Browser… waiting meanwhile, and frees it at every end (`BrowserImportStatusTests`).
  - The summary: one line per imported kind, singular or plural, and none for empty kinds; a second identical import changes no history page, an address that two profiles list counts once, and a result containing only pinned tabs already present and skipped shortcuts means nothing was imported.
- `BrowsingTests`, with the plan's tests in a new `SidebarImportTests.swift`:
  - Without a record entry, the plan merges spaces and folders by name, skips pinned tabs and favorited addresses already present, gives a new Persona its imported spaces or, when they bring nothing to favorite, Personal, and is empty for a second identical import.
  - With the entry from the first import, a second import adds nothing after the recorded favorite tab moved to another address and the recorded space was renamed; an untitled space merges into the "Space \<n>" it became; a recorded item that is gone imports again; a recorded space the user deleted, after its folder and tab moved to another space, does not come back empty; the default destination is the recorded Persona.
  - Open tabs go to their spaces with tab groups as folders of open tabs and a later window in its own space, and a second import, with or without the record, adds none; a recorded tab the user closed comes back and one the user moved does not; after the first window closes, the window that moved up brings only its new tabs; an `imports.json` without `openTabs` reads as having none.
  - The record writes and reads back its entries, drops the IDs of gone items, gone Personas, and entries left with neither, and reads an undecodable `imports.json` as empty and moves it to `imports.unreadable.json` at the first write.
  - `SiteSearchStore.add(_:)` skips keywords in use and shortcuts `canSave` rejects; an undecodable `site-search.json` moves to `site-search.unreadable.json` at the first write.
  - `SpaceTint.nearest`: each system tint's own color maps to it, and a color below 20% saturation maps to gray.
  - `SidebarMigrationTests.swift`: a sidebar file read through the sheet's model, imported with `addImport`, saved, and read again by a new session. After a favorite moves to another space, is renamed and navigates, and its original space is renamed, a second import adds nothing, keeps the tabs' IDs and order, and leaves the source files unchanged.

## Implementation order

These were the implementation stages of V.13. They explain dependencies between the reader, session and interface. Follow [AGENTS.md](../AGENTS.md) for current work.

1. Readers. The `Import` files above except the sheet and the controller, and the `ImportTests` target. Nothing calls the new readers yet; the file import keeps its behavior on the shared bookmark trees and copy step.
2. Session entry point. `SidebarImport.swift` with the record, `addImport(_:to:record:)`, `addFavorites(_:in:)` (the file import passes the current Persona), `SiteSearchStore.add(_:)` and its handling of an unreadable file, `SpaceTint.nearest`, and their tests. Nothing in the interface calls `addImport` yet.
3. Interface. `BrowserImportSheet.swift`, `importFromBrowser(in:)`, the menu item and the shared summary. The bundle checks below cover the flow described in feature row 57.

## Checks with the app

Run from the bundle launched through `open`, on a test Persona or a fresh Application Support folder:

1. Without Full Disk Access, the Chrome and Safari sections ask for access, and Open System Settings opens the pane their definitions name. Note which list in Privacy & Security shows Arch after Chrome's denial, whether Full Disk Access alone opens Chrome, and whether `access(2)` reports `EPERM` for both; set Chrome's setting in its definition and in this note from the result. After the grant, returning to Arch lists their profiles, or the sheet says to quit and reopen.
2. An Arc profile imported into a new Persona brings its spaces with their names and tints, their favorite tabs and folders in order, and its pinned tabs. Importing again after moving an imported favorite tab to another page and renaming an imported space adds nothing, even from another Persona's window. Opening an imported favorite tab for the first time adds a visit to History, and with Tab Names on the tab may get a suggested name.
3. A Chrome profile brings the bar's bookmarks as pinned tabs, its folders as favorite folders in a space named Chrome, history in the Library’s History tab, and its shortcuts in Settings ▸ Search ▸ Site Search Shortcuts.
4. With Full Disk Access, Safari brings the Favorites bar, its folders in a space named Safari, the reading list, its open tabs and tab groups, history, and cookies.
5. The search engine choice changes Settings ▸ Search ▸ Default Search.
6. Every imported item survives relaunch, and File ▸ Import Bookmarks and History… still imports an exported HTML file.
7. A Chrome profile with open windows brings each window's tabs, pinned tabs, and tab groups; importing again adds none. Cookies keep a site signed in, after the Keychain's prompt. Checked extensions open their Web Store reviews one after another.

## Open decisions

1. The Open System Settings link, `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`, is undocumented, as is any anchor check 1 finds for Chrome's setting. It is a URL opened by `NSWorkspace`, not a framework API, so it is not listed under Private APIs. If the anchor stops working, System Settings opens at Privacy & Security. Confirm that it needs no flag.
2. Safari's own export of browsing data, which could bring history without Full Disk Access. Its format was not checked.
3. Dia's actual layout, once it can be checked.
4. Safari's site permissions and zoom levels, once files with entries can be checked.
5. Dia's Keychain item for its cookies, once Dia can be checked.
