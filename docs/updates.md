# App Updates

Arch updates itself with Sparkle, the open-source macOS update framework (row 37 in `docs/features.md`). Every update comes from GitHub Releases in the public repository `taeyoon0137/arch-browser`. Arch runs no update server. A release notice in CloudKit's public database only wakes Arch to check sooner (Release notice). Its checks send no system profile, and Arch keeps no analytics.

## Design

- `Package.swift` pins Sparkle to 2.10.1 as a dependency of the `Arch` app target only. SwiftPM fetches Sparkle's release and tools (`generate_keys`, `sign_update`, `generate_appcast`) into `.build/artifacts/sparkle/Sparkle/`.
- `AppUpdates` in the app shell owns Sparkle's `SPUStandardUpdaterController`. Only an app bundle whose Info.plist names the feed and public key gets one. A build run outside a bundle, or a bundle without the key, has no updater, menu item, or update controls in Settings.
- The app menu has Check for Updates… after About Arch. Sparkle's controller handles it and enables it when no check is running.
- Settings ▸ General has Updates. Check for Updates Automatically turns Sparkle's scheduled checks on or off, and with them background downloads: Sparkle allows automatic downloads only while automatic checks are on. Last Checked shows the last check's time. Settings ▸ About Arch, below the sidebar's sections, shows the short version with Check for Updates beside it, and the build number folded under Build, Engines, and Installation. `Preferences` holds these controls in `AppUpdateControls`, which the app shell connects to Sparkle, so the module does not depend on Sparkle.
- `scripts/bundle_app.sh` writes these Info.plist keys:

| Key | Value |
|---|---|
| `SUFeedURL` | `https://github.com/taeyoon0137/arch-browser/releases/latest/download/appcast.xml` |
| `SUPublicEDKey` | The EdDSA public key, when one is set |
| `SUEnableAutomaticChecks` | true, so Sparkle checks without first asking for permission |
| `SUAutomaticallyUpdate` | true, so a scheduled check downloads and prepares an update in the background |
| `SUScheduledCheckInterval` | 86400 seconds, one day |
| `SUEnableSystemProfiling` | false; the updater also sets `sendsSystemProfile` to false at start |

- The feed address always serves the latest release's appcast, so each appcast lists only its release. Sparkle compares `sparkle:version`, the build number (`CFBundleVersion`, the build's time in UTC as YYYYMMDDHHMM), which increases with each build.
- A check downloads the appcast from GitHub. When the appcast lists a newer build, Sparkle downloads the DMG, checks its EdDSA signature against `SUPublicEDKey`, and installs the app from it only if the signature matches. The same DMG serves manual downloads and automatic updates.
- Arch also starts a background check with `SPUUpdater.checkForUpdatesInBackground()` when it launches, right after the updater starts, and each time it becomes active (`NSApplication.didBecomeActiveNotification`). It does so only while automatic checks are on, while no check or prepared update holds the updater (`sessionInProgress`), and at most once in 15 minutes since the updater's last check of any kind (`lastUpdateCheckDate`, which Sparkle sets when a check starts). `UpdateCheckThrottle` in `Preferences` holds that rule. These checks show nothing and find updates as a scheduled check does. A release notice also starts one right away (Release notice).
- A scheduled or background check that finds an update downloads and prepares it in the background, with no alert. When the update is ready to install on quit, Sparkle calls the updater delegate's `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`. `AppUpdates` returns true, which takes over the update, and passes its version and the block to `BrowserSession.readyUpdate`. The sidebar then shows Relaunch to Update above the bottom bar on the selected row's white fill with a soft shadow, so that it stands out, with the version in its tooltip. Clicking it runs the block, and Sparkle installs the update and relaunches Arch. If the user quits instead, Sparkle installs the update on quit. Check for Updates… still shows Sparkle's standard window.

## What's New

The release notes ship inside the app, in `Packages/ARCH/Sources/Browsing/Resources/WhatsNew.md`. `swift build` copies the file into the `Browsing` module's resource bundle, which `scripts/bundle_app.sh` copies into `Contents/Resources` with the other module bundles. Arch reads no notes from the network. The GitHub release body names only the version, build, and commit (`scripts/publish_release.sh`), and the repository keeps no changelog, so this file is the notes' only source.

- Writing them: before a release, add a section at the top of the file, a `## ` heading that names the release, such as its version and date, and a list of what changed for the user. Older sections stay below it. HTML comments hold the file's instructions and never show. The notes are content, shown as written, in English.
- Showing them: Help ▸ What's New, and `whats-new://` typed in the command palette, open them as an internal page over the page area (`WhatsNewPageView`), as `flags://` opens its page; Close, Escape, ⌘W, or selecting a tab leaves it. The page draws the Markdown natively with the agent panel's text (`AgentMarkdownText`) in the body style, and a link opens in a new tab. It needs no web view, because the notes are Markdown, not HTML.
- After an update: at launch, when the file's first heading differs from the one the user last saw (`ARCHWhatsNewSeen` in Arch's defaults, `WhatsNewRecord`), Arch opens the page once in the sidebar target. A new profile, whose onboarding shows at that launch, takes the heading as seen without the page. Links that other apps open at launch put it off to a later launch, so it never covers them. A release whose notes did not change shows nothing. Each time the page shows, its heading counts as seen.

## Release notice

A published release wakes running copies of Arch through CloudKit, so that they need not wait for the daily check or the next activation. Arch runs no server for it, and Sparkle still does every check, download, signature check, and installation from the GitHub release.

- What is sent: after the release workflow publishes a release, the Release notice workflow runs `scripts/post_release_notice.py`, which saves one record, `latest`, of type `ArchRelease` in the public database of the container `iCloud.xyz.taeyoon.arch`, Production environment. It holds only `build` (Int64, the release's `CFBundleVersion`) and `version` (String, `CFBundleShortVersionString`). Each release replaces it (`forceReplace`).
- Who can read it: the public database is readable by any copy of the app and anyone with the container's API access, and the record holds nothing that the public GitHub release does not already show. Only the maintainer's server-to-server key writes it; once set as CloudKit setup step 4 says, the record type's security roles give other iCloud users no create or write access.
- What Arch sends: nothing about the user or the Mac. A copy entitled to the container with CloudKit and push saves a query subscription `arch-release` on `ArchRelease` in the public database, firing on creation and update with a silent push (`shouldSendContentAvailable`). At launch, or when automatic checks are turned on, it reads the subscription by its ID once and saves it only if the database does not have it, so each iCloud account has one. CloudKit stores that subscription under the user's iCloud account so that Apple's push service can reach the Mac.
- What the app does: `AppUpdatePush` registers for remote notifications while Check for updates automatically is on, sharing the registration with sync (`RemoteNotificationRegistration`), so either one turning off keeps it while the other needs it. Turning automatic checks off gives up the release notice's share; the subscription stays and its pushes no longer reach Arch. `AppDelegate`'s `application(_:didReceiveRemoteNotification:)` passes each push to `AppUpdates`, which reads it with `CKNotification(fromRemoteNotificationDictionary:)`. Only a push whose `subscriptionID` is `arch-release` counts; sync's `CKSyncEngine` handles its own pushes. The notice starts `checkForUpdatesInBackground()` right away, without the 15-minute limit, but only while automatic checks are on and no check or prepared update holds the updater (`ReleaseNotice.allowsCheck`). The update then downloads and appears as Relaunch to Update as with any background check.
- Logging: under the category Updates (subsystem `xyz.taeyoon.arch`), `AppDelegate` logs whether the remote notification registration received a device token or failed, never the token, and the CloudKit subscription ID of each push it receives, sync's included. `AppUpdates` logs each release notice's decision: it started a background check, or it skipped one because automatic checks are off or a check or prepared update holds the updater (`ReleaseNotice.decision`). `log show --last 10m --predicate 'subsystem == "xyz.taeyoon.arch" AND category == "Updates"'` shows them.
- Delivery, measured on December 6 with the installed 0.1.0 (202612051831) and the system log: the push arrives minutes after the save, not seconds. CloudKit sends a push that has only `content-available` at priority 5, and the two pushes after saves at 22:13:34 and 22:46:17 KST reached Arch 2 minutes 15 seconds and 3 minutes 35 seconds later; each started a background check within milliseconds. Apple's documentation says the system coalesces CloudKit notifications and does not guarantee background pushes, and a save 3 minutes before another made no push of its own. A save whose fields are unchanged still counts as an update and fires the subscription, so `forceReplace` of the same release wakes Arch again. CloudKit sends the subscription's push for a change made with the server-to-server key. The app needs no `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` for delivery, since CloudKit's daemon registers the token with CloudKit itself; Arch implements it only to log. To check a notice, wait about 5 minutes after the save before reading `SULastCheckTime` or the log.
- Builds without the entitlements, such as local bundles signed without a provisioning profile, create no CloudKit object, register for nothing, and show no error. A failed subscription save (no iCloud account, a record type missing in the build's CloudKit environment, or a subscription not yet promoted from Development) goes to the log under the category Updates and is tried again at the next launch or when automatic checks are turned on.
- `.github/workflows/release-notice.yml` (Release notice) is a workflow of its own, so a failed notice shows as its own failed run and never as a failed release. A release published with the job's `GITHUB_TOKEN` starts no `release` event, so it runs on `workflow_run` when a Release run completes, and only when that run succeeded. It finds the release by the tag on the commit that run built. Without the secrets `CLOUDKIT_KEY_ID` and `CLOUDKIT_PRIVATE_KEY` it skips with a notice. An HTTP error or a refused record fails it after the release exists. On an HTTP error the script also prints the environment and the first 8 characters of the key ID, never the key: a 401 `AUTHENTICATION_FAILED` can mean a key ID from the other environment or a key that does not match the ID.
- To save the notice again without rebuilding or republishing, run Release notice from the Actions tab. Its optional input `tag` names the release; empty means the latest. It downloads that release's `appcast.xml`, reads `sparkle:version` as the build number and `sparkle:shortVersionString` as the version, stops unless the tag is `v<version>-<build>`, and runs `scripts/post_release_notice.py --build <build> --version <version>` with the same secrets and the Production environment. It reads only the repository's contents (`contents: read`), runs on the release runner, and, run by hand, fails when either CloudKit secret is missing.
- Signing: the script follows the CloudKit Web Services Reference, Accessing CloudKit Using a Server-to-Server Key. It signs `<date>:<body hash>:<subpath>`, where the date is ISO 8601 in UTC without fractional seconds, the body hash is the base64 SHA-256 of the request body, and the subpath is `/database/1/iCloud.xyz.taeyoon.arch/production/public/records/modify`, with ECDSA and SHA-256 through `openssl dgst -sha256 -sign`, and sends the base64 signature in `X-Apple-CloudKit-Request-SignatureV1` with `X-Apple-CloudKit-Request-KeyID` and `X-Apple-CloudKit-Request-ISO8601Date`. The reference does not name the signature's hash; Apple's CloudKit JS signs with SHA-256. The key reaches `openssl` through a pipe and is never written to a file. `--dry-run` prints the request without signing it.

### CloudKit setup for the release notice

1. In CloudKit Console, container `iCloud.xyz.taeyoon.arch`, Development: create the record type `ArchRelease` with the fields `build` (Int(64)) and `version` (String). Add a queryable index on `recordName` so the record browser can list it.
2. Create the query subscription `arch-release` once in Development, from a build signed with a development profile whose entitlements name the container's Development environment: the same record type, predicate, options, and notification info that `AppUpdatePush` saves. CloudKit refuses a subscription created first in Production ("attempting to create a subscription in a production container"), and Apple's `CKSubscription` documentation says to create subscriptions in development and then promote them.
3. Deploy the schema to Production.
4. After the first release notice has saved `latest` in Production, in Schema ▸ Security Roles (in Development, then deployed to Production) for `ArchRelease`, keep Read for World and Write for Creator and remove Create from Authenticated, so that no other iCloud user can save an `ArchRelease` record and set off pushes. The first save needs Create. With these roles in Production, the key still replaces `latest`. If a later notice fails with a permission error, give Authenticated Create back.
5. In the container's Production environment, create a server-to-server key (Tokens & Keys ▸ Server-to-Server Keys) from an EC P-256 key pair, and keep the private key outside the repository. A key belongs to the one environment it was created in.
6. Set the repository secrets `CLOUDKIT_KEY_ID` (the key ID that CloudKit Console shows) and `CLOUDKIT_PRIVATE_KEY` (the private key's PEM text).

The key acts as the maintainer in the public database, so the record's creator is the maintainer, and each release replaces the same record.

## The bundle

`scripts/bundle_app.sh` copies `Sparkle.framework`, with its `Installer.xpc` and `Downloader.xpc` services, the `Autoupdate` helper, and `Updater.app`, into `Contents/Frameworks`. SwiftPM links the app against `@rpath/Sparkle.framework`, so the script adds `@executable_path/../Frameworks` to the executable's run paths and removes the run paths that point into the build folder.

The script first signs the bundle with `--deep`, which signs the helper apps and CEF framework. It then copies Sparkle's framework into the bundle and signs it from the inside out with the same identity and the hardened runtime, following Sparkle's documentation: the two XPC services (only the downloader keeps its entitlements), `Autoupdate`, `Updater.app`, and the framework. A final signing seals the app, with the provisioning profile's entitlements if it has a profile. Ad-hoc signing follows the same steps. The script ends with `codesign --verify --deep --strict`. With `ARCH_HARDENED_RUNTIME=1`, the script signs each part with the hardened runtime instead, as Notarization describes.

## Keys

Sparkle's EdDSA (ed25519) key pair signs and checks the update DMGs.

- The private key stays with the maintainer and never goes into the repository, a build, or a release. The release pipeline reads the `ARCH_SPARKLE_PRIVATE_KEY` secret. `release_app.sh` gets its location from `ARCH_SPARKLE_KEY_FILE` or `ARCH_SPARKLE_KEY_ACCOUNT`, set in the environment or in git-ignored `.release.env`. The repository does not record the key's location.
- The public key is the default value of `SPARKLE_PUBLIC_KEY` in `scripts/bundle_app.sh`. `ARCH_SPARKLE_PUBLIC_KEY` overrides it for one run.
- If the private key is lost, installed copies can never update again. Keep a copy safe outside the repository, such as in an encrypted backup.

## Release pipeline

Each push to `main` releases Arch. `main` only fast-forwards to `develop` (`AGENTS.md`, Branches), so each push publishes the tested code from `develop`. `.github/workflows/release.yml` runs on a GitHub-hosted Apple silicon runner with Xcode 27, using the `xcode-27` label or the label set in the repository variable `ARCH_RELEASE_RUNNER`. It also runs from the Actions tab (`workflow_dispatch`). Releases run one at a time.

1. It stops with an error naming each missing secret listed below, except the optional CloudKit secrets.
2. It selects the newest Xcode 27, downloads the pinned CEF with `ARCH_CHROMIUM_TOKEN`, and runs `swift build -c release`.
3. It creates a keychain for the job, imports the Developer ID identity and Apple's Developer ID intermediate certificate, and stores the notary credentials there under the profile `arch-release`.
4. It runs `ARCH_HARDENED_RUNTIME=1 ./scripts/bundle_app.sh release` with the Developer ID identity and provisioning profile, giving the app the Production CloudKit environment.
5. Notarize and sign the update: it runs `./scripts/release_app.sh` with `ARCH_NOTARY_PROFILE`, `ARCH_NOTARY_KEYCHAIN`, and `ARCH_SPARKLE_KEY_FILE`. The script notarizes and staples the app, builds and codesigns the DMG, notarizes and staples the DMG, and signs it for Sparkle; it publishes nothing.
6. Publish the release: it runs `./scripts/publish_release.sh`, which tags the pushed commit `v<version>-<build>` and publishes only the DMG and `appcast.xml` with the job's `GITHUB_TOKEN`. A failure here names publishing alone, after notarization and signing passed.
7. It deletes the keychain and key files even if a step fails.

The version is `VERSION` in `scripts/bundle_app.sh`; change it on `develop` before releasing a new version. The tag uses the build time as its build number, giving each release a new tag.

The workflow reads these repository secrets (Settings ▸ Secrets and variables ▸ Actions). GitHub never displays their values, even in logs:

| Secret | Contents |
|---|---|
| `ARCH_CHROMIUM_TOKEN` | A fine-grained personal access token with read access only to the contents of `taeyoon0137/arch-chromium`, for its engine releases |
| `ARCH_DEVELOPER_ID_P12` | The Developer ID Application certificate and private key, exported as a .p12 file and base64-encoded |
| `ARCH_DEVELOPER_ID_P12_PASSWORD` | The .p12 file's export password |
| `ARCH_PROVISIONING_PROFILE` | The Developer ID provisioning profile for `xyz.taeyoon.arch`, with iCloud and push, encoded in base64 |
| `ARCH_NOTARY_KEY` | An App Store Connect API key (.p8) with the Developer role |
| `ARCH_NOTARY_KEY_ID` | That key's ID |
| `ARCH_NOTARY_ISSUER` | The issuer ID above the App Store Connect key list |
| `ARCH_SPARKLE_PRIVATE_KEY` | The Sparkle private key exported by `generate_keys -x` |
| `CLOUDKIT_KEY_ID` | Optional: the CloudKit server-to-server key ID for the release notice |
| `CLOUDKIT_PRIVATE_KEY` | Optional: that key's private key, PEM text of an EC P-256 key |

`./scripts/set_release_secrets.sh` sets them with the GitHub CLI without printing a value. It exports the Developer ID Application identity from the Keychain with a new random password, takes the Developer ID provisioning profile that lists its certificate from Xcode's profile folder, and exports the Sparkle key named in `.release.env`. It asks for the App Store Connect key file, its key ID, the issuer ID, and the token, and deletes its temporary files on exit.

## Release steps

This manual procedure is for an explicitly requested release from this Mac. A push to `main` or a release workflow dispatch already starts publication. Choose one release path. For repository work, follow [AGENTS.md](../AGENTS.md#branches).

1. Verify the approved commit is already on GitHub and the working tree is clean, including untracked build inputs. The release tag identifies that commit.
2. Build and bundle the release configuration with `swift build -c release` and then `./scripts/bundle_app.sh release`. For notarization, use `ARCH_HARDENED_RUNTIME=1 ./scripts/bundle_app.sh release` instead.
3. Run `./scripts/release_app.sh` to check the result. It copies the app under `build/release/<build number>/`. With `ARCH_NOTARY_PROFILE` set, it submits the copy in a temporary zip for notarization and staples the app. It uses dmgbuild 2.0.0 (MIT), which it installs with its pinned `ds_store` and `mac_alias` into a virtual environment at `build/dmgbuild` with Python 3.11 or later, to create `Arch-<version>-<build>.dmg` in UDZO format without Finder; the release workflow installs Python 3.12 for it. The `Arch` volume contains `Arch.app` and a symbolic link to `/Applications`, and its window (`scripts/dmg_settings.py`) is 640×400 points with no toolbar or sidebar. Its background is `resources/dmg/background.tiff`, an Arch window as a silhouette with the sidebar on the left and the page on the right, which `./scripts/dmg_background.sh` renders through WebKit from `resources/dmg/background.svg` at 1× and 2×; the 104-point icons sit in the page, Arch on the left and Applications on the right, with an arrow in the app icon's colors between them, and the page's bottom carries a gray tribute line, "In Loving Memory of Arc". The app's name keeps its extension in the window: dmgbuild hides an extension by writing Finder information on the bundle, which makes every copy of the app, Sparkle's included, fail `codesign --verify --strict` ("detritus not allowed"), as the releases from `202612031633` to `202612041508` did. It codesigns the DMG with `ARCH_SIGN_IDENTITY` or the app's signing identity, using a secure timestamp. With `ARCH_NOTARY_PROFILE` set, it then notarizes and staples the DMG. It then mounts the DMG and stops the release unless the app in it passes `codesign --verify --deep --strict`, and with `ARCH_NOTARY_PROFILE` also `spctl -a -t exec`. Sparkle installs an update by swapping the new bundle from the DMG for the installed one (`SUPlainInstaller`, `swapItemAtURL`), so the next update also clears the Finder information an earlier release left on an installed copy. `sign_update` signs the DMG with the private key specified by `ARCH_SPARKLE_KEY_FILE` or `ARCH_SPARKLE_KEY_ACCOUNT` (Keys). The script checks that signature against the app's `SUPublicEDKey` and writes `appcast.xml`, whose enclosure names the DMG and its byte length. Without `--publish`, it prints the `gh release create` command it would run. A dry run without `ARCH_NOTARY_PROFILE` disables the secure timestamp to stay offline and accepts an ad-hoc-signed app.
4. Run `./scripts/release_app.sh --publish` to publish `v<version>-<build>` as the latest release of `taeyoon0137/arch-browser`, with only the DMG and `appcast.xml` as its assets.

The script stops before uploading if the app lacks a feed or public key, its signature fails verification, or the DMG's Sparkle signature does not match the app's public key.

## Notarization

Gatekeeper blocks downloaded apps that are not notarized. Sparkle removes the quarantine attribute from updates it installs, but the first download from the release page keeps it, so Gatekeeper checks that copy. `scripts/release_app.sh` notarizes and staples both the app and the DMG only when `ARCH_NOTARY_PROFILE` names a `notarytool` keychain profile; otherwise, it warns and continues without notarization. The script staples the app before building the DMG and staples the DMG before signing it for Sparkle, so the appcast signature covers the final download.

Notarization requires the hardened runtime and a secure timestamp on every executable. Sparkle's parts always have the hardened runtime. The rest of the bundle gets it only with `ARCH_HARDENED_RUNTIME=1`, which is off by default to keep the everyday build unchanged until a hardened build has been tested in the app. With `ARCH_NOTARY_PROFILE` set, `scripts/release_app.sh` checks every Mach-O file in the bundle and stops before notarizing if any lacks the hardened runtime, listing those files and the command to run first.

With `ARCH_HARDENED_RUNTIME=1`, `scripts/bundle_app.sh` drops `--deep` and signs each part from the inside out with `--options runtime --timestamp`: the CEF framework's libraries in `Libraries`, the CEF framework, the five helper apps, `arch-cli`, Sparkle's parts, and last the app. It writes the helpers' entitlements to `build/ArchHelperJIT.entitlements` and adds the app's keys to `build/Arch.entitlements`. The entitlements follow Chromium's own macOS signing configuration:

| Executable | Entitlements | Reason |
|---|---|---|
| `Arch` | The provisioning profile's (iCloud, push), `com.apple.security.device.audio-input`, `com.apple.security.device.camera`, `com.apple.security.personal-information.location` | Pages may use the microphone, camera, and location after the user allows them; the hardened runtime denies access without these keys. Bluetooth, USB, and printing have no hardened runtime key. |
| `Arch Helper`, `Arch Helper (Renderer)`, `Arch Helper (GPU)` | `com.apple.security.cs.allow-jit` | V8 and WebAssembly in the renderer, and SwiftShader in the GPU process, compile code into memory mapped with `MAP_JIT`. The app sets CEF's `browser_subprocess_path` to `Arch Helper`, so it runs every subprocess, renderers included. |
| `Arch Helper (Plugin)`, `Arch Helper (Alerts)`, `arch-cli`, the CEF framework and its libraries | None | The alerts helper compiles no code, as in Chromium. The pinned Chromium never launches the Plugin helper. |

No executable gets `com.apple.security.cs.allow-unsigned-executable-memory`: every part that writes code maps it with `MAP_JIT`. None gets `com.apple.security.cs.disable-library-validation`, because the script signs the frameworks with the app's identity. The app gets no `allow-jit`: WebKit pages run in the system's WebKit processes, and plugins' JavaScriptCore syntax checks in the app run without its compiler. A hardened build requires a signing identity and stops instead of falling back to ad-hoc signing, because library validation rejects ad-hoc frameworks and the notary service accepts only Developer ID.

The default build keeps the linker's ad-hoc signatures on the CEF framework's libraries, because `--deep` signs only nested code in standard locations. The hardened build signs them too.

## User steps

These steps require the user's action, credentials, or approval:

1. Keep a safe copy of the private key separate from the release Mac.
2. Install one hardened build, made with `swift build -c release` and `ARCH_HARDENED_RUNTIME=1 ./scripts/bundle_app.sh release`, and use it for a day before making the hardened runtime the default. Check that pages load and run scripts on Chromium and WebKit, that WebGL and video play, that a page can use the camera, the microphone, and location after you allow them, that iCloud sync and notifications work, that plugin scripts report syntax errors, that `arch-cli` answers, and that Check for Updates… runs.
3. To release from this Mac, store a notary profile once with `xcrun notarytool store-credentials <profile name>`, using an app-specific password or an App Store Connect API key, and set `ARCH_NOTARY_PROFILE=<profile name>` when releasing from a hardened build.
4. For the release pipeline, create the App Store Connect API key and the token, then run `./scripts/set_release_secrets.sh` (Release pipeline). It also needs the Developer ID Application identity and the Developer ID provisioning profile on this Mac.
5. Approve the first release: a push to `main` or `./scripts/release_app.sh --publish`.
