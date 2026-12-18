# Web Store installs design

## Purpose and scope

- This note describes the design for installing web extensions from the Web Store, Google's extension store for browsers built on Chromium, as `webExtension` plugins (`docs/plugins.md`, Web extensions as plugins). It covers the package proof that IV.26 built, the client, staging, and store page hosts that IV.17 built, the entry points that IV.18 built, Chromium's store button that IV.19 built, the updates that IV.20 built, and row 44 of `docs/features.md`. The password managers that use it, 1Password and iCloud Passwords, are covered in `docs/password-managers.md` (the host discovery and proof gate that IV.21 built, the install script and the status in Settings that IV.22 built, and IV.13).
- The user installs an extension from its store page in a tab, from a store address or an extension identifier pasted into Settings ▸ Extensions or the palette, and from the install sheet. Arch downloads the package from Google's public update endpoint for that identifier, checks the CRX3 package's signatures and its identifier, stages it for review in the existing sheet, and installs it for the engines its package supports, as with a `.crx` file the user selects.
- This reverses the open decision in `docs/plugins.md` that allowed no direct installs from an online store. Arch still runs no server or vendor backend of its own: it calls Google's public endpoints, and only when the user acts.
- Arch calls the store the Web Store. Keep store host names and the original install button's product name in `WebStore.swift` constants and this note. Tests use those constants. See the [project naming rules](../AGENTS.md#maintain-the-record).
- This design uses no private API and needs no flag on `flags://`.

## Facts this design relies on

- An extension's identifier is 32 letters from `a` to `p`: the first 128 bits of the SHA-256 digest of its public key, each hexadecimal digit written as a letter (`docs/plugins.md`, Identifier).
- An extension's store page is `https://chromewebstore.google.com/detail/<slug>/<identifier>`, on the store's own host. The slug is optional, and a query or fragment may follow. Older addresses, `https://chrome.google.com/webstore/detail/<slug>/<identifier>`, redirect there. The store's other pages, such as categories and search, contain no identifier.
- Chromium's extension updater requests `https://clients2.google.com/service/update2/crx` with one `x` parameter per extension: a URL-encoded `id=<identifier>&v=<version>&installsource=ondemand&uc`, `v=0.0.0.0` for an extension it does not have, and `prodversion`, the browser's Chromium version, `acceptformat=crx3`, and the Mac's `os` and `arch` values. With `response=updatecheck`, the response is update protocol 2.0 XML: a `gupdate` element with an `app` element per identifier, each with `appid` and `status`, and an `updatecheck` element inside it with `status` (`ok` with `codebase`, `version`, `hash_sha256`, and `size`, `noupdate`, or an error such as `error-unknownApplication`). `codebase` is an HTTPS address of the package. An `app` whose `status` is an error has no `updatecheck`.
- On 2026-11-13, `curl` from this Mac asked the endpoint about 1Password (`aeblfdkhhhdcdjpifhhbdiojplfjncoa`) with `prodversion=156.0.8078.48` and no personal data. With the parameters above, `app` had `status="ok"` and `updatecheck` had `status="ok"`, `version="8.12.44.33"`, an HTTPS `codebase`, `hash_sha256`, and `size="18374695"`, beside what Arch ignores: the attributes `fp`, `protected`, and `cohort`, and a `daystart` element. Without `prodversion` or without `acceptformat=crx3`, `updatecheck` said `noupdate`, as it did with `prodversion=60.0.0.0` and with the current version as `v`; without `uc` in `x`, `app` had no `updatecheck`. Leaving out `os`, `arch`, `installsource=ondemand`, or `response=updatecheck` changed nothing, nor did an empty `Accept-Language` or a user agent in URLSession's form. An unknown identifier got `<app appid="…" status="error-unknownApplication"/>`, and two `x` parameters got both `app` elements in one answer, in the order asked. The package at `codebase` came without a redirect and had the answer's size and SHA-256 digest.
- URLSession sends the user's preferred languages as `Accept-Language` unless the request sets the header, and a request that sets it to an empty value sends it empty, as a local listener showed on 2026-11-13. It also sends a user agent of the app's name and version and the versions of CFNetwork and Darwin.
- A CRX3 file is `Cr24`, the format version 3, and the header's length, each a 32-bit little-endian number, then the header, a `CrxFileHeader` protocol buffer message, then a `.zip` archive. The header contains: `sha256_with_rsa` (2) and `sha256_with_ecdsa` (3), repeated `AsymmetricKeyProof`s, each a public key as DER `SubjectPublicKeyInfo` (1) and a signature (2); and `signed_header_data` (10000), a `SignedData` message whose `crx_id` (1) is the first 16 bytes of the developer key's SHA-256 digest. Each signature covers `CRX3 SignedData`, a zero byte, the length of `signed_header_data` as a 32-bit little-endian number, `signed_header_data`, and the archive: RSA PKCS #1 v1.5 or ECDSA P-256 over SHA-256.
- A store-published package also carries a proof by the store's publisher key, whose SHA-256 digest Chromium's verifier holds (`kPublisherKeyHash` in `components/crx_file/crx_verifier.cc`). In Chromium 156.0.8078.48, the Chromium of the pinned CEF branch, the digest is `61f7f2a6bfcf74cd0bc1fe2497cc9b04254c658f79f2145392867ea8366367cf`, of a P-256 key, which `CRXArchive.webStorePublisherKeyDigest` copies. Chromium's verifier requires every proof in the header to hold and one to be by the developer's key, and with the publisher format also one by the publisher key; it reads RSA proofs as PKCS #1 v1.5 with SHA-256.
- `components/test/data/crx_file/valid_publisher.crx3` in that source is a store package that Chromium's own tests accept with the publisher proof: two RSA proofs, one the developer's, and an ECDSA proof by the publisher key. On 2026-11-13, `CRXArchive` read it as `webStore` with the identifier `ojjgnpkioondelmggbekfhllhdaimnho`, `valid_no_publisher.crx3` and `valid_test_publisher.crx3`, whose third proof is by Chromium's test publisher key, as `developer`, and refused `unsigned.crx3`, as Chromium's tests expect. On 2026-11-13, `CRXArchive` read the package that the endpoint offered for 1Password (above) as `webStore` with its identifier, which confirms the digest against the endpoint, and a temporary test, not kept, staged it through `WebStoreClient` and `WebStoreInstaller` with the proof and origin `webStore`, leaving no download in `Staging/`, and got the unknown identifier's message for `aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`.
- Since IV.26, `CRXArchive` checks the signatures and writes the developer's key into the manifest (Package proof; `docs/plugins.md`, Identifier). Arch's engine hands the store install flow's prompt to the profile's extension runtime handler with the identifier of the extension in the manifest that the store page passed and the prompt's parent tab, else the active tab of the client window that is its parent window, and answers a prompt that the handler does not take as refused, as when the adapter has no delegate (`ShowClientInstallPrompt` and `CefExtensionRuntimeImpl::ShowPrompt` in `arch-chromium`). Whether the store's page offers its own install button on Arch's engine needs verification.

## Decisions

1. Sources: a store page in a tab, a pasted store address or identifier, and the install sheet. On Chromium tabs, the store's own install button, if the store offers it, starts the same install (see Chromium's store button); on WebKit tabs, Arch's page script enables that button for the same install (see Store page script).
2. One path: every source calls `WebStoreInstaller.stage(_:in:)`, which downloads the current package for the identifier and stages it with the origin `webStore`. User-started installs and updates go through the review sheet. With Sync Plugins on, Arch applies the same staging and proof checks to a missing install received from another Mac, then installs it automatically in the same Persona with the synced grant limited to the package's requests (`docs/plugins.md`, Sync).
3. Proof: a store package must carry a valid developer proof for its identifier and a valid proof by the store's publisher key, and its identifier must match the request. A `.crx` file the user chooses must carry a valid developer proof. Either must hold the web extension of the file's identifier, the only identifier its signatures prove. `plugins.json` records the proof in entries that earlier builds keep as they are (Package proof). This settles how Arch tells a real extension from a package that copies its `key` (`docs/plugins.md`, Open decisions), which the password managers' native apps need (`docs/password-managers.md`).
4. Updates: Arch checks the store for updates to extensions installed from it only when the user clicks Check for Updates in Settings ▸ Extensions and when Settings ▸ Extensions first shows a Persona in an app run. No timer, launch, or background check runs, and an update installs only through its review. Arch therefore adds no update service of its own (row 37).
5. Privacy: a request carries the identifiers and installed versions of the requested extensions, the Chromium version of Arch's engine, and the Mac's `os` and `arch`. It carries no cookies, language, install dates, or ping parameters: it sends an empty `Accept-Language` and keeps the system's user agent. It uses an ephemeral `URLSession` without cookie storage, cache, or stored credentials, as the AI providers' requests and site icons do.
6. Reviews from a tab open in Settings ▸ Extensions in the tab's Persona, like Install Package for \<Engine>… from the site settings popover, so every review appears in one place.
7. Personas: a plugin belongs to a whole Persona. With two or more Personas, the review sheet names it by the Persona / Space rule (`docs/windows-personas.md`, Persona rule 7), as the Delete Persona card does: a review that starts from a tab or a window says "Installs in the Persona of “Work / Research” for all its spaces." with the tab's space or the window's current space, and a review started in Settings ▸ Extensions, which shows a Persona without a space, says "Installs in “Work” for all its spaces." Settings ▸ Extensions' Persona picker lists Personas alone. The store row in the site settings popover and the palette names no Persona.

## Install flow

1. Resolve: `WebStore.extensionID(in:)` reads a store page's address, and `WebStore.extensionID(from:)` reads pasted text: a store address, or a bare identifier, ignoring case and trimming spaces at either end.
2. Ask: `WebStoreClient.releases(of:)` queries the endpoint for the identifier with `v=0.0.0.0` and returns its `WebStoreRelease`: the version, the package's address, its SHA-256 digest when the response provides one, and its size. An identifier unknown to the store is refused with "The Web Store has no extension with the identifier “…”."; another status, `noupdate` among them, with "The Web Store did not offer “…”: \<status>."; an answer that is not the update protocol's XML, or an offer without its address or version, with "The Web Store's answer could not be read."; and a status other than HTTP 200 with "The Web Store answered with HTTP status 503.". A client without a Chromium version asks nothing: "Arch cannot ask the Web Store without the version of its Chromium engine."
3. Compare: when the Persona has that extension version installed from the store, the sheet says "“1Password” 8.11.2 is installed, the Web Store's current version." with Done, and downloads nothing.
4. Download: into `Staging/<UUID>.crx` in the Persona's folder (`PluginManager.stagingDirectory`, which the manager clears at launch), from an HTTPS address only, following redirects only to HTTPS addresses ("The Web Store offered the package at an address without HTTPS."), and stopping once it exceeds 256 MB, or before it starts when the response's size does ("The package from the Web Store is larger than 256 MB."). A file whose size or digest differs from the response's is deleted and refused with "The download from the Web Store is damaged. Try again."
5. Stage: `PluginManager.stage(_:origin:)` stages the file as a `.crx` file with the origin `webStore(<identifier>)`. It refuses a package without the store's publisher proof ("The package is not signed by the Web Store."), one whose identifier differs from the request or that holds no web extension, such as a script plugin with `plugin.json` ("The Web Store sent the package of another extension."), and a theme, whose manifest has `theme` ("“…” is a theme, which Arch does not use."). The engines check it like any web extension package (`docs/plugins.md`, Engine versions ▸ Coverage), and the installer deletes the downloaded file once the package is staged or refused; `stage(_:origin:)` leaves it in place.
6. Review: the line under the name says "Version 8.11.2 · From the Web Store". The review matches the package against installed plugins like any other package: an installed identifier makes it an update, with the warning about another source when the installed plugin came from a file, and it can join a plugin as an engine version. Install works as for files, turning a new plugin on, with Touch ID for every website or `nativeMessaging` while Ask for Touch ID before giving a plugin every website is on.

Network failures show the system's message, such as "The Internet connection appears to be offline.". The sheet shows progress during the request and download, and Cancel cancels the task of `stage(_:in:)`, which then throws `CancellationError`, at whatever step it comes, for the sheet to close without a message: it stops the request or the download, deletes the partial file, and discards a package that staging finished meanwhile. `stage(_:in:)` asks and downloads nothing for a Persona that the user deleted (`PluginManager.isClosed`) and throws `PluginError.closed`; a download under way when the Persona goes would run to its end, so the store sheet in Settings ▸ Extensions cancels its task when its Persona is deleted, as when the sheet closes.

## Entry points

Built in IV.18.

- Settings ▸ Extensions: Add Extensions ▸ Add Extension ▸ Install from Web Store Link… opens the store sheet, `WebStoreInstallSheet`, the first step of `PluginInstallSheet`, titled "Install from Web Store Link", with the line "Paste an extension’s Web Store link or extension ID. Arch downloads the package for you to review." and one field, "Web Store Link or Extension ID", which also takes a bare identifier, and whose Continue button becomes available once `WebStore.extensionID(from:)` reads an identifier in the text. A start from a tab or the palette already names the extension, so its sheet asks the store at once and shows neither the field nor Continue unless that fails; an update's sheet asks at once too. A sheet for an engine's package is titled, for example, "Install “Reader” for Chromium Tabs", and an update's "Update “Reader” from the Web Store". While `stage(_:in:)` runs, the field is disabled and a spinner says "Getting the extension from the Web Store…"; a failure shows its message in red under the field, which the user can change and continue again; the installed message shows with Done; and a staged package's review takes the sheet's place.
- The install sheet: Install Package for \<Engine>… is a menu with Install from File…, the open panel, and Install from Web Store Link…, the store sheet. It is under Engine Packages on a plugin's detail screen in Settings ▸ Extensions, in the install sheet's last step, where the store sheet takes the sheet's place, and in the detail screen's missing-package notice. The store's package then becomes that engine's version, as with a file. The popover's Install Package for \<Engine>… still opens Settings with the open panel, and the plugin's detail screen there offers both.
- A tab on a store page: the Extensions section of the site settings popover starts with a Web Store row: "Install This Extension…" or, when the tab's Persona has a plugin of the identifier from any source, the plugin's name, the pair's name for a version of one (`WebStoreInstaller.installedPlugin(of:among:)`), with "Installed" at the row's end. The group shows for the row alone, with the footnote (`WebStorePageRow.note`) "Opens the extension's review in Settings before it installs." or, for an installed extension, "Manage it for this Persona in Settings ▸ Extensions." The palette lists Install Extension from This Page… while the window's selected tab is on a store page that no internal page or preview panel covers, once the typed words begin the row's name or the text names the page's extension, as the page's address that ⌘L starts with does. Both call `BrowserSession.installFromWebStore` with the tab's Persona and space, or the window's current space for a pinned tab's live tab, which the app shell sets like `installEngineVersion`: it opens Settings ▸ Extensions at the Persona with the store sheet started for the identifier, and the review names the Persona with the space (Decision 7).
- The site settings popover's extension tiles always end with a plus tile, Get Extensions, which closes the popover and opens the store's front page (`WebStore.homeURL`) in a new tab of the window, where a store page's row then installs the extension.
- The palette: typed text that `WebStore.extensionID(from:)` recognizes adds an Install from the Web Store… row right below the default row, which does the same in the window's Persona and current space; text that names the extension of the selected tab's store page shows Install Extension from This Page… instead.
- Settings ▸ Extensions answers a start from a tab or the palette (`PluginsRequest`), as Install Package for \<Engine>… from the popover, once the list it shows has no sheet (Install in Other Personas… among them), open panel, or staging of a chosen package under way, so that a store download or a review in progress stays. A start for the shown Persona then opens in its list; one for another Persona first shows that Persona's list, which answers it. A later start for the shown Persona works as the first, also after the Settings window was closed. `BrowserSession.installAllFromWebStore` starts the store sheets for the extensions a browser import brings (`WebStoreInstall`, each in its Persona with the other Personas checked under Also Install In): `PluginsRequests` queues them, and each opens once the review before it has closed, installed or not, with its usual review. A start from a tab or the palette meanwhile opens next, before the waiting ones, and stays the user's even when another start puts it back in line; a start already open, next, or waiting is not added again. The list marks the request it answers before the next one becomes pending, so the section does not switch Persona under a review that just opened. A review from the queue with more waiting shows Skip \<n> Remaining, counting the next one and those behind it that the user did not start, and drops them; closing the Settings window drops them too, and `PluginsRequests` drops a deleted Persona's requests through its own subscription to the Personas, with or without the section. Each store request dropped posts `webStoreInstallDidEndNotification`, as its sheet's close would, so that onboarding stops waiting for it. A list that goes away with its Persona while its store sheet shows posts it too, since the sheet may close without its dismiss handler. A request for a plugin's package whose plugin is gone by the time the list answers is dropped and no longer counts as one the user started.
- With two or more Personas, every review that Settings ▸ Extensions opens names the Persona (`PluginInstallSheet.personaSentence(persona:space:among:)`): from a tab or the palette, with the tab's or the window's space, and otherwise alone, the review of Add Extension ▸ Create a Feature with AI… among them.

### Several Personas

- A review of a new plugin or extension, from the Web Store, a file, or a folder, has an Also Install In section while there are other Personas: All Personas, with more than one Persona to choose, then a checkbox per Persona, named alone since a plugin belongs to the whole Persona (`BrowserSession.displayedPlace(ofPersona:space:among:)` without a space). All start unchecked, so the review installs in its own Persona only. A Persona that has a plugin of the identifier, or of either identifier of a pair, shows "Installed already" and cannot be checked. An update stays in its Persona, so the section is left out then. A package for one engine that joins an installed plugin, from Install Package for \<Engine>… or from the review's choice, has the section too, listing the other Personas whose copy of that plugin has no package for another engine yet (`BrowserSession.pluginPackageTargets(manifestID:besides:)`).
- After Install, the checked Personas get the plugin in the order of the list through `BrowserSession.copyPlugin(_:from:to:)`: the files installed in the review's Persona, taken once into a temporary folder (`PluginManager.snapshot(_:)`), so every checked Persona gets the same version even if the review's Persona updates it meanwhile, then staged in each Persona with their origin and proof (`stage(_:)` with a `PluginPackageCopy` or a `PluginPairCopy`), and installed with the grant and the on or off choice approved in the review, without asking again. An extension from the Web Store stays one in each copy, with its updates. The sheet then shows the result in place of the review: the Personas installed in, those skipped since they had it by then, and each failure with the Persona's name and the reason, then Done, which goes on to the offer of the package for the other engine when the plugin asks for one. That package's review has its own Also Install In, so the Personas that got the plugin can get it too. A plugin in a pair goes with both packages, each with its own grant: the lead package installs first, and when the other package cannot join it, the lead is removed again and the Persona fails with the reason.
- A package for one engine goes to the checked Personas through `BrowserSession.copyPluginPackage(_:from:to:)`: its files taken once, then staged in each Persona and joined to its copy of the plugin as that engine's package, with the grant approved in the review. A Persona whose copy is gone or has a package for that engine by then is skipped; one whose join is refused fails with the reason.
- Each Persona is checked again for the plugin after its files are staged, with no wait before the install, so two copies to one Persona at once install it once and the other reports it as skipped.
- An installed plugin's detail screen in Settings ▸ Extensions has Install in Other Personas…, under Manage Extension, while another Persona can take it: a sheet with the same checklist and Install, which copies the same way, then its result in the sheet. It replaces the one-Persona menu, whose copy opened a review in the target.
- Only the package goes. Settings, storage, secrets, and site data stay in each Persona, as each engine keeps a Persona's extension storage apart, and the texts say so. Each copy installs through the target Persona's own plugin manager, so each engine loads it as for any install in that Persona: an extension that one engine cannot run says so in the review and in Settings as before, and the copy runs on the same engines as the original.
- The Agents Persona is offered like any other Persona when the user checks it, in Also Install In and in Install in Other Personas…. Paths that choose Personas on their own leave it out, as sync leaves the Agents Persona out (`docs/sync.md`, What never syncs), since agents' work stays apart: All Personas checks every Persona but it, and a browser import and onboarding's Install in Every Persona do not install there.
- A plugin that AI wrote cannot be copied from its files (`PluginManager.packageForCopy(of:)`), so its review and its section offer neither.
- A browser import that brings one extension to several Personas opens one review for it, in the first Persona that brings it, with the others checked under Also Install In (`WebStoreInstall`). An import brings no extension to the Agents Persona, and its summary says so.
- Merge Persona Into… copies with the same origin and proof (`stage(_:)` with a `PluginPackageCopy`), so a Web Store extension stays one in the target and does not point at the source Persona's folder. Onboarding's Install in Every Persona goes through `copyPlugin(_:from:to:)` (`BrowserSession.copyStoreExtension(_:from:)`), so it takes the files once, installs a pair as a pair, and names each failed Persona with the reason.

### Chromium's store button

Built in IV.19.

`EngineExtensionPrompt.Kind` has `install`, which the Chromium adapter reports with the extension's identifier and the prompt's tab. The runtime answers false, so Chromium never installs an extension outside Arch's plugin list, and, when the tab shows a store page (`WebStore.extensionID(in:)`) and the identifier reads as one, asks the host to start Arch's store install for it in the Persona, with the tab for its space (`WebExtensionHost.installFromWebStore(_:persona:tab:)`). A prompt without a tab, from a tab off a store page, or with text that is not an identifier is refused and starts nothing. The store's button asks before the Persona may have any extension, while the runtime attaches the engines only for the first extension it checks, loads, or removes, so the runtime becomes the delegate of each of the Persona's profiles as the profile starts (`profileDidStart(with:of:)`). The session's host opens the store sheet through `BrowserSession.installFromWebStore` with the tab's space, or for a pinned tab's live tab the space of the window that shows it, as the site settings popover's Web Store row does, so the review names the Persona by Decision 7. WebKit has no store install prompt.

### Store page script

Every tab runs `WebStore.pageScript` in its main frame, in the world `arch.webStore`, from `DOMContentLoaded` on (`TabUnloading.pageScripts(withPluginScripts:inAgentTab:engineDefaults:)`). It acts only on the store's page hosts and leaves every other page alone.

- The store's install button names Google's browser in the page's language, as "Add to Chrome" or "Chrome에 추가". The script replaces that name with Arch's in the text, `aria-label`, and `title` of each button in the section that holds the page's title (`main h1`), and again whenever the store rewrites the button. The store's other buttons that name the product, such as the callout's download offer, keep their text, since they are not in that section.
- The script hides the store's offers to switch browsers on both engines: the notice above the item's section (a sibling before that section whose text names the product) and the Google bar's callout (the element in `#gb` that holds the frame named `callout`, hidden by a style rule).
- WebKit has no store install interface, so the store shows the button disabled there. Where `navigator.userAgentData` is missing, as on WebKit, the script enables the button. A click the user makes on it (`isTrusted`) goes no further into the page and sends `install` through the channel. The tab answers only a main frame's message in a WebKit tab. It takes the identifier from its own address (`WebStore.extensionID(in:)`), never from the page, and opens the store install through the session's host, as Chromium's store button does (`SessionWebExtensionHost.installFromWebStore(_:persona:tab:)`). Chromium keeps the store's own button and its install prompt.
- The page's structure is the store's and may change: then the button keeps the store's text and the offers show again, and nothing else breaks.

## Package proof

- `PluginProof` is `developer`, for a valid developer proof, or `webStore`, for a valid developer proof and a valid proof by the store's publisher key. A package without either has no proof: folders, `.zip` archives, and plugins that AI writes.
- `CRXArchive` checks each proof against one SHA-256 digest of the signed message: an RSA key through Security (`SecKeyCreateWithData` with the key's PKCS #1 bytes from the `SubjectPublicKeyInfo`, and `SecKeyVerifySignature` with `rsaSignatureDigestPKCS1v15SHA256`), and a P-256 key through CryptoKit (`P256.Signing.PublicKey(derRepresentation:)` and a DER signature over the digest). The developer proof is a valid proof by a key whose digest begins with `crx_id`. As in Chromium's verifier, every proof in the header must hold, and a key of the wrong type for its list fails. A `.crx` file whose proofs do not all hold is refused with "The signature of “Packed.crx” does not match its contents.", one where no proof's key has the identifier, or without `crx_id`, with "Packed.crx has no key for its extension's identifier.", and one whose header is not a protocol buffer message with "The header of Packed.crx could not be read.", whatever its origin. Of a field that repeats where the message has one, the last counts, as protocol buffers read it. As Chromium's verifier does before it reads the header, `CRXArchive` also refuses, with "The header of Packed.crx could not be read.", a header whose bytes hold the signature of a `.zip` archive's end of central directory record (`PK` 05 06), ZIP64 end of central directory locator (`PK` 06 07), or ZIP64 end of central directory record (`PK` 06 06), as an unzipper could take the header for the archive's end; Chromium 156 refuses the last behind a feature that is on by default, and Arch refuses it always.
- A `.crx` file's signatures prove the identifier of the web extension whose key staging writes into its `manifest.json`, and no other. Its package must therefore be that web extension: a file whose package is another kind, such as a script plugin with `plugin.json` at its top, beside a `manifest.json` or not, is refused with "Tool.crx holds no web extension.", and one whose extension has another identifier with "Tool.crx has no key for its extension's identifier."; with the origin `webStore`, either is refused with "The Web Store sent the package of another extension.". A script plugin comes in a folder or a `.zip` archive, without proof.
- `plugins.json` keeps the proof in the install entry as `"proof": "developer"` or `"proof": "webStore"`. A proven `.crx` install names its file with `"signedSource": "<file URL>"`, and a store install its origin with `"webStore": "<identifier>"`, each in place of `source`. Builds before IV.26 read an entry only with `source` or `generated` and drop keys they do not know when they write one, so they keep these entries as they are, as entries they cannot read, and do not list those plugins, instead of rewriting them without the proof. An entry with `source` has no proof, even with a `proof` key: a `.crx` file installed before IV.26 counts as unproven until it is reinstalled, and the native app gate says so (`docs/password-managers.md`, Proof gate). A proof value unknown to this build counts as none and stays in the file.
- An update records its own proof. When an update has no proof but the installed plugin does, the review adds: "The installed version is signed by its developer; this package is not."

## Updates

Built in IV.20.

- Check for Updates on the Web Store Updates row under Add Extensions in Settings ▸ Extensions, shown while the Persona has extensions installed from the store (`WebStoreInstaller.hasStoreInstalls(among:)`), checks them every time, up to 25 per request, with their installed versions. Its row says "Checking for updates…", "Last checked at 10:42." (with the date for a check on another day), or why the last check failed in red, such as "The Web Store answered with HTTP status 503.". Settings ▸ Extensions also checks once per Persona per run, when it first shows the Persona (`checkForUpdates(in:onlyOncePerRun:)` with `true`). A check under way for a Persona is never joined by a second one.
- Only installs with the origin `webStore` are checked, each under the identifier of its origin, which its package names, so each version of a pair is checked under its own. Two versions under one identifier make one query with the older version. A Persona without a store install asks nothing and records no check.
- A newer version, by Chromium's version order (one to four dot-separated numbers, compared as numbers, a missing number as 0), appears in the Extension group of the plugin's detail screen in Settings ▸ Extensions, and its row in the list says Update Available, with one row for each version of a pair: "Version 8.12.0 Is Available" with Review Update…. Review Update… opens the store sheet without its field, titled "Update “1Password” from the Web Store" and saying "Arch downloads the update, and you review its access before it installs." It downloads that version as in the install flow without asking the store again (`stageUpdate(of:in:)`), so a version the store published after the check shows only after the next check; stages it as an update of that plugin (`PluginPackage.updates`), also where two versions of a pair share its identifier and the rule in Engine versions ▸ Counterparts would send it to the other one; and puts the review in its place, with newly requested permissions and sites marked New; with no newer version known it says the installed version is the store's current one. A version that is not newer shows nothing, nor does one whose update has installed (`update(of:in:)`).
- A check that succeeds replaces the Persona's results. One that fails records its message and keeps the versions found before, and one that is cancelled leaves the Persona's last check as it was. The results last for the run and belong to the Persona's entries in `WebStoreInstaller.updates` and `updateChecks`, which `forget(_:)` deletes as the session deletes the Persona; a check that ends after the Persona's plugin manager closed records nothing and throws `PluginError.closed`.

## Types

```swift
// Extensions, WebStore.swift, built in IV.17: the store's addresses, which no other file names.
public enum WebStore {
    /// The identifier of the extension whose store page `url` is, or nil for any other address.
    public static func extensionID(in url: URL) -> String?
    /// The identifier that typed or pasted text names: a store page's address, with or without `https://`, or a bare identifier, without case and spaces at either end.
    public static func extensionID(from text: String) -> String?
    /// The update endpoint.
    static let updateEndpoint: URL
    /// The hosts of store pages, the current one first, from which the tests build their addresses.
    static let pageHosts: [String]
    /// The path before the slug and identifier on each page host, in the same order: `detail`, and `webstore/detail` on the older host.
    static let pagePaths: [[String]]
    /// The readers with page hosts that the tests choose.
    static func extensionID(in url: URL, pageHosts: [String]) -> String?
    static func extensionID(from text: String, pageHosts: [String]) -> String?
    /// The text in lowercase when it is 32 letters from `a` to `p` in any case.
    static func identifier(_ text: some StringProtocol) -> String?
}

// Extensions, WebStoreClient.swift, built in IV.17
public struct WebStoreRelease: Equatable, Sendable {
    public let id: String
    public let version: String
    let package: URL
    let sha256: Data?
    let size: Int?
}

/// The store's answer for one identifier.
enum WebStoreAnswer: Equatable, Sendable {
    case release(WebStoreRelease)
    /// Nothing newer than the version asked about, also for an `app` without `updatecheck`.
    case noUpdate
    /// `error-unknownApplication`.
    case unknown
    /// Another status, which messages quote.
    case refused(String)
}

/// The messages of the install flow, as `LocalizedError`.
public enum WebStoreError: Error, Equatable, Sendable {
    case unknownExtension(String), notOffered(String, status: String), alreadyInstalled(name: String, version: String)
    case unreadableAnswer, httpStatus(Int), insecurePackage, packageTooLarge, damagedDownload, noEngineVersion
}

public final class WebStoreClient: Sendable {
    /// `productVersion` is the Chromium version in the CEF version of Arch's engine, such as 156.0.8078.48; requests go through an ephemeral session without cookies, cache, or stored credentials.
    public convenience init(productVersion: String)
    /// Tests pass a session from `makeSession(configuration:)` whose `URLProtocol` answers instead of the network, and a smaller limit.
    init(productVersion: String, session: URLSession, packageSizeLimit: Int = maximumPackageSize)
    static func makeSession(configuration: URLSessionConfiguration = .ephemeral) -> URLSession
    /// The version after `+chromium-` in a CEF version, four dot-separated numbers.
    public static func chromiumVersion(inCEFVersion cefVersion: String) -> String?
    /// The requests for the queries, 25 identifiers to each, with an empty `Accept-Language`.
    func requests(for queries: [(id: String, version: String?)]) -> [URLRequest]
    /// Asks about each identifier, at most 25 to a request, with its installed version, or 0.0.0.0 for nil; throws `noEngineVersion` without a Chromium version.
    func releases(of queries: [(id: String, version: String?)]) async throws -> [String: WebStoreAnswer]
    /// Reads the update protocol's XML with `XMLParser`.
    static func answers(in data: Data) throws -> [String: WebStoreAnswer]
    /// Writes the package to `file`, which must not exist, over HTTPS only, checking its size and digest; a failure or cancellation deletes the file.
    func download(_ release: WebStoreRelease, to file: URL) async throws
}

// Extensions, WebStoreInstaller.swift: one per app, which the session owns. `stage(_:in:)` built in IV.17, `installedPlugin(of:among:)` in IV.18, and the updates in IV.20.
/// A Persona's last update check in the run, as Settings ▸ Extensions shows it.
public enum WebStoreUpdateCheck: Equatable, Sendable { case checking, checked(Date), failed(String) }

@MainActor
public final class WebStoreInstaller: ObservableObject {
    nonisolated public init(client: WebStoreClient)
    /// The plugin that holds the extension `id`, from the store or not, a version of a pair among them; nil also for text that is not an identifier.
    nonisolated public static func installedPlugin(of id: String, among plugins: [InstalledPlugin]) -> InstalledPlugin?
    /// Whether any of the plugins came from the store, which Check for Updates covers.
    nonisolated public static func hasStoreInstalls(among plugins: [InstalledPlugin]) -> Bool
    /// Downloads the current package of the identifier into `PluginManager.stagingDirectory`, unless the Persona has that version installed from the store, and stages it in the Persona of `plugins` with the origin `webStore`. Throws `PluginError.closed` for a closed manager without asking, and `CancellationError` when its task is cancelled, leaving nothing staged.
    public func stage(_ id: String, in plugins: PluginManager) async throws -> PluginPackage
    /// The newer versions that each Persona's last check found, by the plugin they update, for the run.
    @Published public private(set) var updates: [PersonaID: [PluginID: WebStoreRelease]]
    /// Each Persona's last check in the run; none for a Persona not checked yet.
    @Published public private(set) var updateChecks: [PersonaID: WebStoreUpdateCheck]
    /// Asks about the store installs of the Persona of `plugins` (`PluginManager.persona`); `onlyOncePerRun` skips a Persona already checked in the run. Records the outcome in `updateChecks` and throws a failure, `PluginError.closed` for a deleted Persona, and `CancellationError`.
    public func checkForUpdates(in plugins: PluginManager, onlyOncePerRun: Bool) async throws
    /// The newer version found for the plugin while it is installed from the store at an older version.
    public func update(of plugin: InstalledPlugin, in plugins: PluginManager) -> WebStoreRelease?
    /// Downloads the version found for the plugin and stages it as an update of that plugin; throws `WebStoreError.alreadyInstalled` with none, and otherwise as `stage(_:in:)`.
    public func stageUpdate(of plugin: PluginID, in plugins: PluginManager) async throws -> PluginPackage
    public func forget(_ persona: PersonaID)
    /// Chromium's version order: one to four dot-separated numbers, compared as numbers.
    nonisolated static func version(_ version: String, isNewerThan installed: String) -> Bool
}

// Plugins, PluginManager, built in IV.17: `Staging/` in the Persona's folder, where the store's downloads wait, and whether the session closed the manager as it deleted the Persona.
public var stagingDirectory: URL
public private(set) var isClosed: Bool
// Plugins, PluginManager, public in IV.20: the Persona, by which the installer keeps its update results.
public let persona: PersonaID

// Plugins, built in IV.26
public enum PluginProof: String, Hashable, Sendable { case developer, webStore }
// PluginOrigin
case webStore(String)
// PluginPackage, and InstalledPlugin as a `var`
public let proof: PluginProof?
// PluginPackage: "The installed version is signed by its developer; this package is not." for an unsigned package that updates a plugin with a proof.
public func proofWarning(updating installed: InstalledPlugin) -> String?
// PluginManager: stages a downloaded `.crx` file with the origin `file` or `webStore`, refusing a store package without the store's proof, with another identifier, or for a theme; the file stays for the caller to delete.
public func stage(_ file: URL, origin: PluginOrigin) async throws -> PluginPackage
// CRXArchive, internal: the publisher key's digest, which `PluginManager`'s internal initializer takes as `publisherKeyDigest` for tests.
static let webStorePublisherKeyDigest: Data

// ARCHEngine, EngineExtensionPrompt.Kind, built in IV.19
case install

// Extensions, WebExtensionHost, built in IV.19: `tab` gives the review its space.
func installFromWebStore(_ id: String, persona: PersonaID, tab: any EngineWebContents)
// WebExtensionRuntime, internal: reads store pages, on hosts that stand in for the store's in the tests.
var storePageReader: (URL) -> String?

// Browsing, BrowserSession, built in IV.17: the app shell passes `ChromiumEngine.extensionRuntimeVersion`, the CEF version, read without starting CEF, and for the native app links and their gate `BrowserSource.nativeMessagingHostFolders` and `ChromiumEngine.systemNativeMessagingHosts` (`docs/password-managers.md`, Host discovery and Proof gate).
public let webStore: WebStoreInstaller
public init(registry: EngineRegistry = .shared, userDataDirectory: URL, builtInPlugins: [any BuiltInPlugin.Type], cefVersion: String?, nativeMessagingHostFolders: [URL] = [],
            chromiumNativeMessagingHosts: URL? = nil) throws
/// Built in IV.18. Set by the app shell: opens Settings ▸ Extensions at the Persona with the store sheet started for the identifier, and a review that names the Persona with the space, if any. `installEngineVersion` passes the tab's space too.
public var installFromWebStore: ((Persona.ID, Space.ID?, String) -> Void)?
public var installEngineVersion: ((Persona.ID, Space.ID?, PluginID, EngineKind) -> Void)?
/// IV.20: deleting a Persona also calls `webStore.forget(_:)`.
func deletePersona(_ id: Persona.ID)
/// Public for Settings ▸ Extensions' reviews.
public static func displayedPlace(ofPersona id: Persona.ID, space: Space?, among personas: [Persona]) -> String?

// Browsing, built in IV.18: what the entry points in tabs and the palette offer, from `WebStore`'s readers or, in tests, readers with hosts that stand in for the store's.
struct WebStoreReader { var page: (URL) -> String?; var text: (String) -> String?; static let store: WebStoreReader }
/// The popover's row on a store page, nil on another page.
enum WebStorePageRow: Equatable {
    case install(String), installed(String)
    init?(pageURL: URL?, installedName: (String) -> String?, reader: WebStoreReader = .store)
    var title: String
}
/// The palette's rows: `pageExtension` for Install Extension from This Page…, `typedExtension` for Install from the Web Store….
struct PaletteWebStoreRows: Equatable {
    init(text: String, pageURL: URL?, reader: WebStoreReader = .store)
}

// Preferences, built in IV.18: the store sheet, the first step of `PluginInstallSheet`, which starts with `.review(_:)` or `.webStore(_:)` and names the Persona in its review. IV.20 adds `update`, the plugin of Review Update…, for which the sheet has no field and calls `stageUpdate(of:in:)`.
struct WebStoreStart { var text: String; var versionOf: PluginID?; var engine: EngineKind?; var update: PluginID?; var startsAtOnce: Bool }
struct WebStoreInstallSheet: View
static func personaSentence(persona: Persona.ID, space: Space?, among personas: [Persona]) -> String?  // PluginInstallSheet
// PreferencesWindowController
public func showWebStoreInstall(of id: String, in persona: Persona.ID, space: Space.ID?)
public func showPlugin(_ plugin: PluginID, in persona: Persona.ID, space: Space.ID?, installingVersionFor engine: EngineKind)
```

`Preferences` depends on `Extensions` in `Package.swift` for the store sheet.

## Tests

- Proof (`ExtensionsTests`, `CRXProofTests.swift`): a `.crx` file that the test signs is refused when its archive changed after signing, and when a second proof, by a test publisher key, does not hold though the developer's does. `CRXFile` in `CRXFile.swift` signs the files.

## Checks with the app

Check 1 also covers the client with the Chromium version that the app shell passes; regression check 63 in `docs/plan.md` holds checks 1 and 2 with the entry points' details, and IV.13 runs them. Run from the bundle launched through `open`, using a test Persona or a fresh Application Support folder:

1. Settings ▸ Extensions ▸ Add Extension ▸ Install from Web Store Link… with a public extension's store address, and with its bare identifier, shows its review with "From the Web Store", installs it, and it runs on the engines its review names. Cancel during the spinner leaves `Staging/` empty, and the identifier again says it is installed with Done. A plugin's Install Package for \<Engine>… ▸ Install from Web Store Link… reviews the store's package as that engine's version.
2. On a store page in a WebKit tab and in a Chromium tab, the site settings popover's Web Store row and the palette's Install Extension from This Page… open the same review in the tab's Persona, and a pasted identifier's Install from the Web Store… opens it in the window's Persona. Each opens it again after Settings ▸ Extensions was opened and closed once. With two Personas, the review names "the Persona of “Work / Research”", deleting the Persona while its store sheet downloads closes the sheet and leaves its `Staging/` empty, and a start for another Persona while a store sheet downloads waits until that sheet closes. On Chromium, note whether the store offers its own install button; if it does, the button opens the same review in the tab's Persona, naming "the Persona of “Work / Research”" with two Personas, also in a Persona without any extension, and Chromium installs nothing until the review's Install.
3. Check for Updates finds nothing for a current extension and says when it checked. After the `version` in the installed copy's `manifest.json` is lowered while Arch is not running, opening Settings ▸ Extensions checks once and offers Review Update…, whose review updates the plugin; showing another Persona and back asks nothing again, Check for Updates asks again, and offline it shows the system's message (regression check 64).
4. A pasted theme identifier is refused with its message.
5. On a store page, the install button reads "Add to Arch" in the page's language on both engines, and the store's notice and callout that offer to switch browsers do not show. In a WebKit tab the button is enabled and opens the same review as the site settings popover's Web Store row.

## Risks

1. The endpoint is Google's, undocumented for other browsers, and may change its parameters or refuse a `prodversion` it considers old. The failure appears as a message, and the `.crx` file path still works.
2. The store may serve some extensions only to browsers it recognizes. Such an extension fails at step 2 with the store's status.
3. The publisher key can change. A new key causes every store install to fail with "The package is not signed by the Web Store." until Arch carries the new digest.
4. Installed packages keep only the proof from their installation. Arch cannot detect whether the developer later loses a key to someone else.
