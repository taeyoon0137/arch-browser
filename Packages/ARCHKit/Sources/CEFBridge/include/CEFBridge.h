// Objective-C interface to the Chromium Embedded Framework (CEF). Swift sees only these types. The C++ API stays inside the bridge.
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurfaceRef.h>

NS_ASSUME_NONNULL_BEGIN

/// The application class required by CEF. Create it with `sharedApplication` before any other use of `NSApplication`.
///
/// `terminate:` called inside CEF's work, as ⌘Q is when a Chromium page leaves the key to the main menu, runs again once that work has returned, because CEF cannot close its browsers from inside it. A subclass that does work of its own before calling `super` checks `ARCHCEFRuntime.isRunningWork` first.
@interface ARCHCEFApplication : NSApplication
/// Receives each attribute an assistive app sets on the application, before AppKit handles it. Some assistive apps ask a browser to build its accessibility tree this way, through undocumented attributes.
@property (nonatomic, copy, nullable) void (^accessibilityAttributeHandler)(NSString *attribute, id value);
/// Whether `terminate:` first ends the windows' sheets with Cancel. Off by default, so a quit the user may still cancel leaves them showing; the app turns it on once the user has agreed to quit.
@property (nonatomic) BOOL endsSheetsAtTerminate;
@end

typedef NS_ENUM(NSInteger, ARCHCEFDownloadState) {
    ARCHCEFDownloadStateInProgress,
    ARCHCEFDownloadStateComplete,
    ARCHCEFDownloadStateCanceled,
    ARCHCEFDownloadStateInterrupted,
};

/// Permissions a page can request. One request may combine several permissions.
typedef NS_OPTIONS(NSUInteger, ARCHCEFPermission) {
    ARCHCEFPermissionCamera = 1 << 0,
    ARCHCEFPermissionMicrophone = 1 << 1,
    ARCHCEFPermissionScreenCapture = 1 << 2,
    ARCHCEFPermissionGeolocation = 1 << 3,
    ARCHCEFPermissionNotifications = 1 << 4,
    ARCHCEFPermissionClipboard = 1 << 5,
    ARCHCEFPermissionMidi = 1 << 6,
    /// Windows opened without a user gesture. No page requests it; only `setPermissionSetting:` sets it, where Allow turns Chromium's popup blocker off for the site.
    ARCHCEFPermissionPopups = 1 << 7,
};

/// The answer Chromium's profile keeps for a site's permission.
typedef NS_ENUM(NSInteger, ARCHCEFPermissionSetting) {
    /// No answer: the site asks again.
    ARCHCEFPermissionSettingAsk,
    ARCHCEFPermissionSettingAllow,
    ARCHCEFPermissionSettingBlock,
};

/// A cookie's `SameSite` attribute, as Chromium keeps it.
typedef NS_ENUM(NSInteger, ARCHCEFCookieSameSite) {
    /// No policy, which Chromium treats as `Lax`.
    ARCHCEFCookieSameSiteUnspecified,
    /// `SameSite=None`, which Chromium accepts only on a secure cookie.
    ARCHCEFCookieSameSiteNoRestriction,
    ARCHCEFCookieSameSiteLax,
    ARCHCEFCookieSameSiteStrict,
};

/// A cookie as the bridge passes it between Swift and CEF's cookie manager.
@interface ARCHCEFCookie : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, copy) NSString *domain;
@property (nonatomic, copy) NSString *path;
/// `nil` for a session cookie.
@property (nonatomic, copy, nullable) NSDate *expires;
@property (nonatomic) BOOL secure;
@property (nonatomic) BOOL httpOnly;
@property (nonatomic) ARCHCEFCookieSameSite sameSite;
@end

@class ARCHCEFBrowser;

/// What the app does for a request context's pages that no browser holds. Every call comes on the main thread.
@protocol ARCHCEFRequestContextDelegate <NSObject>
/// A service worker of the context asks for a new tab that loads `url`, as `clients.openWindow()` does after a click on its notification (an experimental CEF API of Arch's engine, VI.8). Return YES and call `completion` once with the tab's browser right after making it, or with nil when no tab opened; the bridge hands CEF the browser as soon as CEF has created it, before its first page loads. Return NO to leave the request to Chromium, which opens a window of its own that the bridge closes.
- (BOOL)cefRequestContextOpenTabWithURL:(NSString *)url
                             completion:(void (^)(ARCHCEFBrowser *_Nullable browser))completion NS_SWIFT_NAME(cefRequestContextOpenTab(withURL:completion:));
@end

/// A Chromium profile: cookies, site storage, caches, and the permission answers it keeps. Browsers of different contexts never share a render process. Until `ARCHCEFRuntime` initializes and once it begins to shut down, calls change nothing and completions still run.
@interface ARCHCEFRequestContext : NSObject
/// The app's side of the context's requests that come from no browser. The global context has no handler of its own in CEF, so the bridge gives its storage one through a context that shares it.
@property (nonatomic, weak, nullable) id<ARCHCEFRequestContextDelegate> delegate;
/// The global context, whose profile is `Default` under the root cache path. Ready once the runtime initializes.
@property (class, nonatomic, readonly) ARCHCEFRequestContext *globalContext;
/// A context whose profile lives at `cachePath`, which must name a direct child of the root cache directory, with no traversal or symlink at the child itself. Nil for any other path or before the runtime initializes. Browsers can use it at once; cookie, storage, and permission calls wait, in order, until Chromium reports the context and its cookie store initialized.
- (nullable instancetype)initWithCachePath:(NSString *)cachePath;
/// A fresh independent request context with an empty cache path. All profile data stays in memory until its last browser and context are released. Nil before the runtime initializes.
+ (nullable instancetype)createEphemeralContext NS_SWIFT_NAME(makeEphemeral());
/// A fresh request context with a new off-the-record profile of `parent`'s profile and an empty cache path. Its cookies, site storage, caches, and permission answers stay in memory and are shared with neither `parent` nor another context. Extensions installed in `parent`'s profile run in its browsers when `parent` allows them off the record (`setExtension(_:incognitoEnabled:)`), using the state they keep in `parent`'s profile. Nil before the runtime initializes or while `parent` has no CEF context.
+ (nullable instancetype)createOffTheRecordContextOf:(ARCHCEFRequestContext *)parent NS_SWIFT_NAME(makeOffTheRecord(of:));
- (instancetype)init NS_UNAVAILABLE;
/// Calls `completion` once on the main thread with every stored cookie, or with none when the store cannot be read.
- (void)visitAllCookies:(void (^)(NSArray<ARCHCEFCookie *> *cookies))completion;
/// Stores each cookie as if the URL at the same index had set it, then calls `completion` once on the main thread.
- (void)setCookies:(NSArray<ARCHCEFCookie *> *)cookies forURLs:(NSArray<NSString *> *)urls completion:(void (^)(void))completion;
/// Deletes every stored cookie that `test` accepts, then calls `completion` once on the main thread after the store has applied the deletions. `test` runs on the main thread.
- (void)deleteCookiesPassingTest:(BOOL (^)(ARCHCEFCookie *cookie))test
                      completion:(void (^)(void))completion NS_SWIFT_NAME(deleteCookies(passingTest:completion:));
/// Clears what each origin, such as `https://example.com`, stores besides cookies: local storage, IndexedDB, Cache Storage, service workers, and file systems. The DevTools protocol's `Storage.clearDataForOrigin` runs in a hidden browser of this context that closes afterwards, so no tab keeps a DevTools client; a quit meanwhile waits for it as for the tabs. Calls `completion` once on the main thread.
- (void)clearStorageForOrigins:(NSArray<NSString *> *)origins completion:(void (^)(void))completion NS_SWIFT_NAME(clearStorage(forOrigins:completion:));
/// Empties this context's HTTP cache, in memory and on disk, for every site, with the DevTools protocol's `Network.clearBrowserCache` in a hidden browser as above. Calls `completion` once on the main thread.
- (void)clearHTTPCacheWithCompletion:(void (^)(void))completion NS_SWIFT_NAME(clearHTTPCache(completion:));
/// Forgets every user name and password this context's network context keeps from answered HTTP sign-ins, for every site and proxy, with CEF's `ClearHttpAuthCredentials`. Calls `completion` once on the main thread, also when the context has none.
- (void)clearHTTPAuthCredentialsWithCompletion:(void (^)(void))completion NS_SWIFT_NAME(clearHTTPAuthCredentials(completion:));
/// Sets the answer the profile keeps from Chromium's own permission prompt, which it gives without asking again, for `origin` and each of `permissions` that the prompt can ask for. Screen capture never reaches the prompt, so nothing is kept for it.
- (void)setPermissionSetting:(ARCHCEFPermissionSetting)setting forPermissions:(ARCHCEFPermission)permissions origin:(NSString *)origin;
/// Forgets the sign-out that the profile recorded for an identity provider of federated sign-in (FedCM) whose origin a cookie of one of `cookieDomains` reaches: a domain with a leading dot reaches the domain and its subdomains, as `.example.com` reaches `https://idp.example.com`, and one without reaches its host alone, as a host-only cookie does, so that the next request asks the provider for its accounts again instead of opening its sign-in page at once. Only the providers that the profile keeps a record for are read; a recorded sign-in, and a provider no domain reaches, stay as they are.
- (void)forgetIdentityProviderSignOutForCookieDomains:(NSArray<NSString *> *)cookieDomains NS_SWIFT_NAME(forgetIdentityProviderSignOut(forCookieDomains:));
@end

#pragma mark - Extensions

@class ARCHCEFBrowser;
@class ARCHCEFExtensionWindow;
@class ARCHCEFExtensionPopup;

/// Where an extension's host permissions apply.
typedef NS_ENUM(NSInteger, ARCHCEFExtensionSiteAccess) {
    /// Chromium withholds them outside the sites given with it: elsewhere, the extension runs on a site only after the user runs its action there or allows it on the site.
    ARCHCEFExtensionSiteAccessOnClick,
    ARCHCEFExtensionSiteAccessOnAllSites,
};

/// What a prompt of the extension runtime asks.
typedef NS_ENUM(NSInteger, ARCHCEFExtensionPromptKind) {
    /// More permissions, as `permissions.request()` asks; the messages are Chromium's sentences for them.
    ARCHCEFExtensionPromptKindPermissions,
    /// An install from the store; the messages are the permissions' sentences.
    ARCHCEFExtensionPromptKindInstall,
    /// A reload of the tab so that blocked actions run; the messages are the names of the waiting extensions.
    ARCHCEFExtensionPromptKindReload,
};

/// An extension installed in a profile, as Chromium's extension runtime lists it.
@interface ARCHCEFExtension : NSObject
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy) NSString *version;
/// The folder it loads from.
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly) BOOL isEnabled;
/// Whether the extension runs in this profile's off-the-record profiles (`setExtension(_:incognitoEnabled:)`).
@property (nonatomic, readonly) BOOL isIncognitoEnabled;
@end

/// An extension's action as it shows on one tab.
@interface ARCHCEFExtensionAction : NSObject
@property (nonatomic, readonly, copy) NSString *extensionIdentifier;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *badgeText;
@property (nonatomic, readonly) BOOL isEnabled;
/// Whether Chromium kept the extension from running on the tab's site, so that it waits for the user to allow it there.
@property (nonatomic, readonly) BOOL wantsSiteAccess;
/// Nil while the icon loads.
@property (nonatomic, readonly, nullable) NSImage *icon;
@end

/// What the app does for the extensions of one request context. Every call comes on the main thread.
@protocol ARCHCEFExtensionsDelegate <NSObject>
/// An extension loaded, was enabled or disabled, unloaded, or was uninstalled.
- (void)cefExtensionsDidChange;
/// The action of the extension changed on `browser`, or on every tab for nil.
- (void)cefExtensionActionDidChange:(NSString *)extensionIdentifier browser:(nullable ARCHCEFBrowser *)browser NS_SWIFT_NAME(cefExtensionActionDidChange(_:browser:));
/// Shows the popup of an action that ran on `browser`: put `popup.view` in a view of the app's at `popup.preferredSize` and return YES, or return NO to close the popup.
- (BOOL)cefExtensionsShouldShowPopup:(ARCHCEFExtensionPopup *)popup forBrowser:(ARCHCEFBrowser *)browser NS_SWIFT_NAME(cefExtensionsShouldShowPopup(_:for:));
/// Asks for a new tab that loads `url`, or the app's new tab page for an empty one, in `window` or a window the app chooses for nil, at `index` among the window's tabs or where the app chooses for -1. Return YES and call `completion` with the tab's browser once a window lists it, or with nil when it did not open; return NO to refuse.
- (BOOL)cefExtensionsOpenTabWithURL:(NSString *)url
                           inWindow:(nullable ARCHCEFExtensionWindow *)window
                             active:(BOOL)active
                              index:(NSInteger)index
                         completion:(void (^)(ARCHCEFBrowser *_Nullable browser))completion NS_SWIFT_NAME(cefExtensionsOpenTab(withURL:in:active:index:completion:));
/// Asks to select the tab, as `tabs.update` with `active` does.
- (void)cefExtensionsActivateBrowser:(ARCHCEFBrowser *)browser NS_SWIFT_NAME(cefExtensionsActivate(_:));
/// Asks to close the tab, as `tabs.remove` does.
- (void)cefExtensionsCloseBrowser:(ARCHCEFBrowser *)browser NS_SWIFT_NAME(cefExtensionsClose(_:));
/// Asks for a new window with a tab for each address, or with the new tab page for none. Return YES and call `completion` with the window once its tabs are set, or with nil; return NO to refuse. The bridge answers CEF once the window lists every one of those tabs, each created, or with no window when one of them closes first.
- (BOOL)cefExtensionsOpenWindowWithURLs:(NSArray<NSString *> *)urls focused:(BOOL)focused completion:(void (^)(ARCHCEFExtensionWindow *_Nullable window))completion NS_SWIFT_NAME(cefExtensionsOpenWindow(withURLs:focused:completion:));
/// Asks the user a prompt for the extension, about `browser` or no tab. Return YES and call `completion` once with the answer, or return NO to refuse. An accepted reload prompt reloads the tab.
- (BOOL)cefExtensionsShowPrompt:(ARCHCEFExtensionPromptKind)kind
                      extension:(NSString *)extensionIdentifier
                        browser:(nullable ARCHCEFBrowser *)browser
                       messages:(NSArray<NSString *> *)messages
                     completion:(void (^)(BOOL accepted))completion NS_SWIFT_NAME(cefExtensionsShowPrompt(_:extension:browser:messages:completion:));
@end

/// The Chromium-format extensions of a request context, through Arch's engine's extension runtime (an experimental CEF API, VI.1). Calls that change extensions, and the list, wait until Chromium has initialized the context and loaded its extensions; actions read now and are empty before then.
@interface ARCHCEFRequestContext (Extensions)
/// The app's side of the context's extensions. Setting it the first time starts the runtime with the bridge's handler, which keeps the delegate weakly.
@property (nonatomic, weak, nullable) id<ARCHCEFExtensionsDelegate> extensionsDelegate;
/// Loads the unpacked extension in the folder at `path`, or reloads it, and keeps loading it at later launches until it is removed. Calls `completion` once on the main thread with Chromium's identifier for it or an error.
- (void)loadExtensionAtPath:(NSString *)path completion:(void (^)(NSString *_Nullable identifier, NSString *_Nullable error))completion NS_SWIFT_NAME(loadExtension(atPath:completion:));
/// Uninstalls the extension and deletes its storage. Its files stay.
- (void)removeExtension:(NSString *)identifier NS_SWIFT_NAME(removeExtension(_:));
- (void)setExtension:(NSString *)identifier enabled:(BOOL)enabled NS_SWIFT_NAME(setExtension(_:enabled:));
/// Sets where the extension's host permissions, the sites that its manifest's `host_permissions` and content scripts' `matches` ask for, apply. On all sites, Chromium grants them all and does not use `sites`. On a click, it grants those that `sites`, match patterns such as `https://*.example.com/*`, cover, as runtime host permissions that the profile keeps across reloads and launches, and withholds the rest. Each such call replaces the sites that the previous one granted; the sites allowed on a tab or through `permissions.request()` stay, unless they cover every site or the call follows all sites, which revokes them all. A call that repeats the previous one changes nothing and tells the extension of no change.
- (void)setExtension:(NSString *)identifier siteAccess:(ARCHCEFExtensionSiteAccess)siteAccess sites:(NSArray<NSString *> *)sites NS_SWIFT_NAME(setExtension(_:siteAccess:sites:));
/// Allows or stops the extension in the off-the-record profiles of this context's profile, such as those from `makeOffTheRecord(of:)`, using the state it keeps in this profile. The profile keeps the choice across launches until the extension is removed; changing the choice reloads an enabled extension. Calls from an off-the-record context change nothing.
- (void)setExtension:(NSString *)identifier incognitoEnabled:(BOOL)incognitoEnabled NS_SWIFT_NAME(setExtension(_:incognitoEnabled:));
/// Calls `completion` once on the main thread with the installed extensions, or none once the runtime cannot start.
- (void)extensionsWithCompletion:(void (^)(NSArray<ARCHCEFExtension *> *extensions))completion NS_SWIFT_NAME(extensions(completion:));
/// The actions that show on the browser's page, with icons at the window's backing scale.
- (NSArray<ARCHCEFExtensionAction *> *)extensionActionsForBrowser:(ARCHCEFBrowser *)browser scale:(CGFloat)scale NS_SWIFT_NAME(extensionActions(for:scale:));
/// Runs the extension's action on the browser's page, as a click on it does.
- (void)runExtensionAction:(NSString *)identifier inBrowser:(ARCHCEFBrowser *)browser NS_SWIFT_NAME(runExtensionAction(_:in:));
/// Allows the extension on the origin of the browser's page, which the profile keeps next to the sites that `setExtension(_:siteAccess:sites:)` granted, and runs what Chromium kept it from running there, or asks with a reload prompt where that needs a reload.
- (void)grantExtensionSiteAccess:(NSString *)identifier inBrowser:(ARCHCEFBrowser *)browser NS_SWIFT_NAME(grantExtensionSiteAccess(_:in:));
/// A window that extensions see as `normal`, over the AppKit window that holds `contentView`, which must be in one. Its tabs and focus follow its calls; Chromium creates it once the runtime runs.
- (ARCHCEFExtensionWindow *)makeExtensionWindowForView:(NSView *)contentView NS_SWIFT_NAME(makeExtensionWindow(for:));
@end

/// A window that extensions see, with its tabs in order. Chromium answers `windows.remove` with `performClose:` on the AppKit window, and its frame and state come from it.
@interface ARCHCEFExtensionWindow : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// Lists the window's tabs in order, each a browser of the context, with the active one at `activeIndex`, or -1 for none. A browser that Chromium has not created yet joins once it has. A tab that leaves every window by the end of the current task counts as closed.
- (void)setTabs:(NSArray<ARCHCEFBrowser *> *)tabs activeIndex:(NSInteger)activeIndex NS_SWIFT_NAME(setTabs(_:activeIndex:));
/// Whether the window is the one extensions see as focused.
- (void)setFocused:(BOOL)focused;
/// Takes the window away from extensions. Calls after this do nothing.
- (void)close;
@end

/// An action's popup page, which the app shows in a view of its own until it closes.
@interface ARCHCEFExtensionPopup : NSObject
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly, copy) NSString *extensionIdentifier;
/// The page's view, or nil once the popup has closed.
@property (nonatomic, readonly, nullable) NSView *view;
/// The size the page asks for, in points, between 25 × 25 and 800 × 600.
@property (nonatomic, readonly) NSSize preferredSize;
/// Called when the page asks for another size.
@property (nonatomic, copy, nullable) void (^sizeDidChange)(NSSize size);
/// Called once when the popup closes for any reason, after which its view leaves the app's view.
@property (nonatomic, copy, nullable) void (^didClose)(void);
/// Closes the popup; `didClose` follows.
- (void)close;
@end

/// One download reported by the engine. Values are refreshed before each `cefBrowserDidUpdateDownload:` call.
@interface ARCHCEFDownload : NSObject
@property (nonatomic, readonly) uint32_t identifier;
/// The address after redirects.
@property (nonatomic, readonly, copy) NSString *url;
/// The address the download was requested at, before redirects.
@property (nonatomic, readonly, copy) NSString *originalURL;
/// The destination after the engine chooses it.
@property (nonatomic, readonly, copy, nullable) NSString *path;
@property (nonatomic, readonly) int64_t receivedBytes;
@property (nonatomic, readonly) int64_t totalBytes;
@property (nonatomic, readonly) ARCHCEFDownloadState state;
/// A request made before the engine's first update takes effect with that update.
- (void)pause;
- (void)resume;
- (void)cancel;
@end

typedef NS_ENUM(NSInteger, ARCHCEFDialogKind) {
    ARCHCEFDialogKindAlert,
    ARCHCEFDialogKindConfirm,
    ARCHCEFDialogKindPrompt,
};

/// What a file chooser asks the user to pick, as CEF's file dialog modes name it.
typedef NS_ENUM(NSInteger, ARCHCEFFileChooserMode) {
    ARCHCEFFileChooserModeOpen,
    ARCHCEFFileChooserModeOpenMultiple,
    /// A folder, whose files the page receives.
    ARCHCEFFileChooserModeOpenFolder,
    /// A new or existing file to write.
    ARCHCEFFileChooserModeSave,
};

/// Edit commands a page allows in a context menu. One value may combine several.
typedef NS_OPTIONS(NSUInteger, ARCHCEFEditCommand) {
    ARCHCEFEditCommandCut = 1 << 0,
    ARCHCEFEditCommandCopy = 1 << 1,
    ARCHCEFEditCommandPaste = 1 << 2,
    ARCHCEFEditCommandSelectAll = 1 << 3,
};

/// Modifier keys held during input that the bridge sends to a page.
typedef NS_OPTIONS(NSUInteger, ARCHCEFInputModifiers) {
    ARCHCEFInputModifierShift = 1 << 0,
    ARCHCEFInputModifierControl = 1 << 1,
    ARCHCEFInputModifierOption = 1 << 2,
    ARCHCEFInputModifierCommand = 1 << 3,
};

/// The parts of a key press that the bridge sends to a page.
typedef NS_ENUM(NSInteger, ARCHCEFKeyEventKind) {
    ARCHCEFKeyEventKindDown,
    /// The character that a press types, which the page receives as a keypress and as text.
    ARCHCEFKeyEventKindCharacter,
    ARCHCEFKeyEventKindUp,
};

/// A mouse button that the bridge presses in a page.
typedef NS_ENUM(NSInteger, ARCHCEFMouseButton) {
    ARCHCEFMouseButtonLeft,
    ARCHCEFMouseButtonMiddle,
    ARCHCEFMouseButtonRight,
};

/// Where a page asked a popup to open, from Chromium's window open disposition.
typedef NS_ENUM(NSInteger, ARCHCEFPopupDisposition) {
    /// A new tab in front, as for a link to a new browsing context.
    ARCHCEFPopupDispositionForegroundTab,
    /// A new tab behind, as for such a link the user clicked with Command.
    ARCHCEFPopupDispositionBackgroundTab,
    /// A window with the features the page asked for, as `window.open` with a size asks.
    ARCHCEFPopupDispositionPopup,
    /// A new window, as for such a link the user clicked with Shift.
    ARCHCEFPopupDispositionWindow,
};

/// The referrer Chromium gives a link the user opens in a new tab, from the page's referrer policy and the link: none for a link with `rel="noreferrer"` or from a page whose policy sends none. Pass it to `initWithParentView:url:referrer:requestContext:pageScripts:delegate:` so that the new page gets the same referrer.
@interface ARCHCEFReferrer : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// The referrer's address, empty when the link sends none.
@property (nonatomic, readonly, copy) NSString *url;
@end

/// Actions the media keys send to a frame's media: the page's Media Session handler runs when the page set one; play and pause otherwise reach the media itself.
typedef NS_ENUM(NSInteger, ARCHCEFMediaAction) {
    ARCHCEFMediaActionPlay,
    ARCHCEFMediaActionPause,
    ARCHCEFMediaActionPreviousTrack,
    ARCHCEFMediaActionNextTrack,
};

/// A script the helper's renderer runs in each new document of a browser, in its world's isolated world where the engine makes them, otherwise in the page's main world. The scripts of one world share one channel to the app.
@interface ARCHCEFPageScript : NSObject
- (instancetype)initWithWorld:(NSString *)world source:(NSString *)source runsAtDocumentEnd:(BOOL)runsAtDocumentEnd mainFrameOnly:(BOOL)mainFrameOnly NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly, copy) NSString *world;
/// A JavaScript function expression, which the renderer calls with the world's channel.
@property (nonatomic, readonly, copy) NSString *source;
/// Whether the script waits for `DOMContentLoaded`. Otherwise it runs before the page's own scripts.
@property (nonatomic, readonly) BOOL runsAtDocumentEnd;
@property (nonatomic, readonly) BOOL mainFrameOnly;
@end

/// What a request rule does with the requests it matches.
typedef NS_ENUM(NSInteger, ARCHCEFRequestAction) {
    /// Records them, with their bodies when `recordsBodies` holds.
    ARCHCEFRequestActionObserve,
    /// Cancels them before they leave.
    ARCHCEFRequestActionBlock,
    /// Sends them to `redirectURL`.
    ARCHCEFRequestActionRedirect,
    /// Answers them with `mockStatus`, `headers`, and `body`, sending nothing.
    ARCHCEFRequestActionMock,
    /// Sets `headers`, removes `removedHeaders`, and replaces the body with `body` when it is given.
    ARCHCEFRequestActionModify,
};

/// A rule that the browser process applies to a browser's requests, from the browser process, so that it reaches every request of every document from its start: navigations, subresources, what the page's scripts send, and what its service workers send. Every rule that matches a request applies to it, as the agents' page hook combines them: any block blocks, the first mock answers, the first redirect sends it on, and modifications add up.
@interface ARCHCEFRequestRule : NSObject
/// `pattern` matches the request's address. A rule with a `site` matches only requests of a document whose host is that site or a subdomain of it; one with `methods`, uppercased, only those methods.
- (instancetype)initWithIdentifier:(NSString *)identifier
                           pattern:(NSRegularExpression *)pattern
                              site:(nullable NSString *)site
                           methods:(NSArray<NSString *> *)methods
                            action:(ARCHCEFRequestAction)action NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy, nullable) NSString *site;
@property (nonatomic, readonly, copy) NSArray<NSString *> *methods;
@property (nonatomic, readonly) ARCHCEFRequestAction action;
@property (nonatomic) BOOL recordsBodies;
@property (nonatomic, copy, nullable) NSString *redirectURL;
@property (nonatomic) NSInteger mockStatus;
/// A mock's response headers, or the request headers a modification sets.
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, copy) NSArray<NSString *> *removedHeaders;
/// A mock's response body, or a modification's request body.
@property (nonatomic, copy, nullable) NSString *body;
/// Whether the rule matches a request to `url` with `method` from a document whose host is `documentHost`. Safe on any thread.
- (BOOL)matchesURL:(NSString *)url method:(NSString *)method documentHost:(nullable NSString *)documentHost;
@end

/// A request that request rules matched, as the browser process saw it.
@interface ARCHCEFRequestRecord : NSObject
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly, copy) NSString *method;
/// The kind of resource, as `document`, `subdocument`, `stylesheet`, `script`, `image`, `font`, `media`, `xhr` (also for `fetch`), `ping`, `worker`, or `other`.
@property (nonatomic, readonly, copy) NSString *resourceType;
/// The identifiers of the rules that matched it.
@property (nonatomic, readonly, copy) NSArray<NSString *> *rules;
@property (nonatomic, readonly) NSDate *date;
@property (nonatomic, readonly) BOOL blocked;
@property (nonatomic, readonly) BOOL mocked;
/// Whether a service worker or another worker without a tab sent it.
@property (nonatomic, readonly) BOOL fromWorker;
@property (nonatomic, readonly, copy, nullable) NSString *redirectedTo;
/// The response's status, or 0 without a response.
@property (nonatomic, readonly) NSInteger status;
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *requestHeaders;
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *responseHeaders;
/// The bodies, cut at 8 KB, for a rule that records them.
@property (nonatomic, readonly, copy, nullable) NSString *requestBody;
@property (nonatomic, readonly, copy, nullable) NSString *responseBody;
/// Why the request failed, when it did.
@property (nonatomic, readonly, copy, nullable) NSString *error;
@end

/// One page in a browser's back-forward list.
@interface ARCHCEFNavigationEntry : NSObject
/// The page's place in the list, from 0 for the oldest.
@property (nonatomic, readonly) NSInteger index;
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly, copy) NSString *title;
@end

/// A frame of a browser's page other than its main frame, as CEF knows it when asked.
@interface ARCHCEFFrame : NSObject
/// CEF's identifier of the frame, which names it until it goes or a document of another site replaces its own.
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy) NSString *url;
@end

/// What a context menu opened on, copied from CEF, whose own object lasts only for its callback.
@interface ARCHCEFContextMenuParams : NSObject
/// Where the menu opens, in the coordinates of the browser's parent view.
@property (nonatomic, readonly) NSPoint location;
/// The link's absolute URL, before Chromium replaces disallowed targets with `about:blank#blocked`, so Copy Link keeps the real address. nil without a link.
@property (nonatomic, readonly, copy, nullable) NSString *linkURL;
@property (nonatomic, readonly, copy, nullable) NSString *imageURL;
@property (nonatomic, readonly, copy, nullable) NSString *mediaURL;
/// Video or audio state from CEF's media type and media flags, including streams without a source URL.
@property (nonatomic, readonly, copy, nullable) NSDictionary<NSString *, id> *mediaState;
@property (nonatomic, readonly, copy) NSString *selectionText;
@property (nonatomic, readonly) BOOL isEditable;
/// Whether the menu opened in the main frame rather than in a frame inside the page.
@property (nonatomic, readonly) BOOL isInMainFrame;
@property (nonatomic, readonly) ARCHCEFEditCommand editCommands;
/// Empty unless the menu opened on a misspelled word in an editable field.
@property (nonatomic, readonly, copy) NSString *misspelledWord;
@property (nonatomic, readonly, copy) NSArray<NSString *> *spellingSuggestions;
/// Whether the click is on a file input, which `readContextMenuSelection:completion:` finds before it calls back.
@property (nonatomic, readonly) BOOL isFileInput;
@end

/// What a step of a page's passkey request asks of the user, in the order of CEF's `cef_webauthn_step_t`.
typedef NS_ENUM(NSInteger, ARCHCEFPasskeyStepKind) {
    ARCHCEFPasskeyStepKindSelectAccount,
    ARCHCEFPasskeyStepKindSelectMechanism,
    ARCHCEFPasskeyStepKindSecurityKey,
    ARCHCEFPasskeyStepKindTouchAgain,
    ARCHCEFPasskeyStepKindQRCode,
    ARCHCEFPasskeyStepKindDeviceConnecting,
    ARCHCEFPasskeyStepKindDeviceConnected,
    ARCHCEFPasskeyStepKindPINEntry,
    ARCHCEFPasskeyStepKindPINSetup,
    ARCHCEFPasskeyStepKindError,
    ARCHCEFPasskeyStepKindWaiting,
};

/// What a choice of a passkey step is, in the order of CEF's `cef_webauthn_mechanism_t`.
typedef NS_ENUM(NSInteger, ARCHCEFPasskeyChoiceKind) {
    ARCHCEFPasskeyChoiceKindPasskey,
    ARCHCEFPasskeyChoiceKindSecurityKey,
    ARCHCEFPasskeyChoiceKindDevice,
    ARCHCEFPasskeyChoiceKindBrowserProfile,
    ARCHCEFPasskeyChoiceKindOther,
    ARCHCEFPasskeyChoiceKindICloudKeychain,
    ARCHCEFPasskeyChoiceKindCloudService,
    ARCHCEFPasskeyChoiceKindPassword,
};

/// Why the PIN the user entered last was refused, in the order of CEF's `cef_webauthn_pin_error_t`.
typedef NS_ENUM(NSInteger, ARCHCEFPasskeyPINError) {
    ARCHCEFPasskeyPINErrorNone,
    ARCHCEFPasskeyPINErrorInternalVerificationLocked,
    ARCHCEFPasskeyPINErrorWrongPIN,
    ARCHCEFPasskeyPINErrorTooShort,
    ARCHCEFPasskeyPINErrorInvalidCharacters,
    ARCHCEFPasskeyPINErrorSameAsCurrent,
};

/// Why a passkey request failed, in the order of CEF's `cef_webauthn_error_t`.
typedef NS_ENUM(NSInteger, ARCHCEFPasskeyFailure) {
    ARCHCEFPasskeyFailureNone,
    ARCHCEFPasskeyFailureNoPasskeys,
    ARCHCEFPasskeyFailureNoTransports,
    ARCHCEFPasskeyFailureTimedOut,
    ARCHCEFPasskeyFailureKeyNotRegistered,
    ARCHCEFPasskeyFailureKeyAlreadyRegistered,
    ARCHCEFPasskeyFailureMissingCapability,
    ARCHCEFPasskeyFailureStorageFull,
    ARCHCEFPasskeyFailurePINSoftBlocked,
    ARCHCEFPasskeyFailurePINHardBlocked,
    ARCHCEFPasskeyFailureKeyRemoved,
    ARCHCEFPasskeyFailureDeviceFailed,
    ARCHCEFPasskeyFailureUnrecognized,
};

/// One choice of a passkey step: an account, or a way to authenticate.
@interface ARCHCEFPasskeyChoice : NSObject
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy) NSString *detail;
@property (nonatomic, readonly) ARCHCEFPasskeyChoiceKind kind;
/// Where a passkey is kept, or `ARCHCEFPasskeyChoiceKindOther` when unknown and for choices that are not passkeys.
@property (nonatomic, readonly) ARCHCEFPasskeyChoiceKind store;
@end

/// A step of a page's passkey request that the app shows in place of Chromium's dialog, and its answers. The answers apply while the step is the request's current one, and `selectChoiceAtIndex:`, `submitPIN:`, and `startOver` apply once.
@interface ARCHCEFPasskeyStep : NSObject
@property (nonatomic, readonly) ARCHCEFPasskeyStepKind kind;
/// YES when the page creates a passkey, NO when it signs in with one.
@property (nonatomic, readonly) BOOL isRegistration;
@property (nonatomic, readonly, copy) NSString *relyingPartyID;
@property (nonatomic, readonly, copy) NSArray<ARCHCEFPasskeyChoice *> *choices;
/// The text the QR code encodes, or empty.
@property (nonatomic, readonly, copy) NSString *qrCode;
@property (nonatomic, readonly) BOOL acceptsSecurityKey;
/// The PIN or fingerprint attempts left, or -1 when unknown.
@property (nonatomic, readonly) NSInteger attemptsLeft;
@property (nonatomic, readonly) NSInteger minimumPINLength;
@property (nonatomic, readonly) ARCHCEFPasskeyPINError pinError;
@property (nonatomic, readonly) ARCHCEFPasskeyFailure failure;
@property (nonatomic, readonly) BOOL canStartOver;
- (void)selectChoiceAtIndex:(NSInteger)index;
- (void)submitPIN:(NSString *)pin NS_SWIFT_NAME(submitPIN(_:));
- (void)startOver;
- (void)cancel;
@end

/// What a step of a page's federated sign-in request (FedCM) shows, in the order of CEF's `cef_identity_step_t`.
typedef NS_ENUM(NSInteger, ARCHCEFSignInStepKind) {
    ARCHCEFSignInStepKindAccounts,
    ARCHCEFSignInStepKindLoading,
    ARCHCEFSignInStepKindVerifying,
    ARCHCEFSignInStepKindSignedOut,
    ARCHCEFSignInStepKindError,
};

/// What the site asks the user to do with the account, in the order of CEF's `cef_identity_context_t`.
typedef NS_ENUM(NSInteger, ARCHCEFSignInContext) {
    ARCHCEFSignInContextSignIn,
    ARCHCEFSignInContextSignUp,
    ARCHCEFSignInContextUse,
    ARCHCEFSignInContextContinue,
};

/// One account of a federated sign-in step.
@interface ARCHCEFSignInAccount : NSObject
@property (nonatomic, readonly, copy) NSString *name;
/// What identifies the account to the user, such as an email address.
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, nullable) NSImage *picture;
/// YES when the account signed in to the site before, NO when it would sign up.
@property (nonatomic, readonly) BOOL isReturning;
/// The index of the account's identity provider in the step's `providers`.
@property (nonatomic, readonly) NSInteger providerIndex;
@end

/// One identity provider of a federated sign-in step.
@interface ARCHCEFSignInProvider : NSObject
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, nullable) NSImage *icon;
/// Whether `signInToProviderAtIndex:` offers to sign in to it.
@property (nonatomic, readonly) BOOL canSignIn;
@end

/// A step of a page's federated sign-in request that the app shows, and its answers. The answers apply while the step is the request's current one; `selectAccountAtIndex:`, `showErrorDetails`, `cancel`, and `dismiss` apply once, and `signInToProviderAtIndex:` leaves the step as it is.
@interface ARCHCEFSignInStep : NSObject
@property (nonatomic, readonly) ARCHCEFSignInStepKind kind;
/// YES for a request that the user's click on the page's button started, NO for one the page started by itself.
@property (nonatomic, readonly) BOOL isActiveMode;
/// The site that asks, as the engine shows it.
@property (nonatomic, readonly, copy) NSString *relyingParty;
@property (nonatomic, readonly) ARCHCEFSignInContext context;
@property (nonatomic, readonly, copy) NSArray<ARCHCEFSignInAccount *> *accounts;
@property (nonatomic, readonly, copy) NSArray<ARCHCEFSignInProvider *> *providers;
/// The identity provider's error code for an error step, or empty.
@property (nonatomic, readonly, copy) NSString *errorCode;
@property (nonatomic, readonly) BOOL hasErrorDetails;
- (void)selectAccountAtIndex:(NSInteger)index;
- (void)signInToProviderAtIndex:(NSInteger)index;
- (void)showErrorDetails;
/// Answers for the user who closed the step: the request ends, and one that the page started by itself holds the site back for a while. The verifying step only goes away, and the request goes on.
- (void)cancel;
/// Ends the request for a step that went away without the user; the site is not held back.
- (void)dismiss;
@end

@class ARCHCEFBrowser;

@protocol ARCHCEFBrowserDelegate <NSObject>
- (void)cefBrowserDidCreateView;
- (void)cefBrowserDidChangeTitle:(NSString *)title;
- (void)cefBrowserDidChangeURL:(NSString *)url;
- (void)cefBrowserDidChangeLoadingState:(BOOL)isLoading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
/// Reports that the main frame committed a new document at `url`, before `cefBrowserDidChangeURL:` reports it. Navigations within the document and loads that fail report nothing.
- (void)cefBrowserDidCommitDocument:(NSString *)url;
/// Reports that the main frame finished loading a document. The loading state, unlike this, also follows the frames inside the page.
- (void)cefBrowserDidFinishLoadingDocument;
- (void)cefBrowserDidChangeFaviconURLs:(NSArray<NSString *> *)urls;
/// Reports the search started by `findText:forward:matchCase:findNext:`. `finalUpdate` marks its last report.
- (void)cefBrowserDidFindMatches:(NSInteger)count activeMatchOrdinal:(NSInteger)activeMatchOrdinal finalUpdate:(BOOL)finalUpdate;
/// Asks whether a native popup may open and be adopted through `cefBrowserDidOpenPopup:targetURL:disposition:isUserInitiatedLink:userGesture:`. `isLinkActivation` identifies a trusted anchor default action; a user gesture alone can belong to `window.open`. Return NO before CEF creates the popup.
- (BOOL)cefBrowserCanAdoptPopupAtURL:(NSString *)url disposition:(ARCHCEFPopupDisposition)disposition userGesture:(BOOL)userGesture isLinkActivation:(BOOL)isLinkActivation NS_SWIFT_NAME(cefBrowserCanAdoptPopup(atURL:disposition:userGesture:isLinkActivation:));
/// Reports a popup the page opened, which CEF has created in this browser's browsing context, so the page reaches it through the window `window.open` returned and the popup reaches the page through `window.opener`. `targetURL` is the address the page opened, empty when it gave none. `userGesture` tells whether the page opened it during the user's click or key, as CEF's `OnBeforePopup` reported. Set the popup's `delegate` to keep it. A popup that has none when this returns closes on the next turn of the run loop: CEF owns its page only once the opener shows it, after this callback.
- (void)cefBrowserDidOpenPopup:(ARCHCEFBrowser *)popup targetURL:(NSString *)targetURL disposition:(ARCHCEFPopupDisposition)disposition isUserInitiatedLink:(BOOL)isUserInitiatedLink userGesture:(BOOL)userGesture;
/// Asks whether a navigation or popup to `url` belongs to another app. Return YES to stop it; the delegate then offers the link to that app. `userGesture` is true when the user clicked the link.
- (BOOL)cefBrowserShouldOpenExternallyURL:(NSString *)url userGesture:(BOOL)userGesture;
/// Asks whether a main frame navigation to `url` may go ahead: each one that does not belong to another app, and again before the request of each server redirect, with `isRedirect` set and the redirect's address. Return NO to stop it before its request. `userGesture` is true when the user clicked a link.
- (BOOL)cefBrowserShouldBrowseToURL:(NSString *)url isRedirect:(BOOL)isRedirect userGesture:(BOOL)userGesture isLinkActivation:(BOOL)isLinkActivation isPlainGET:(BOOL)isPlainGET referrer:(ARCHCEFReferrer *)referrer NS_SWIFT_NAME(cefBrowserShouldBrowse(toURL:isRedirect:userGesture:isLinkActivation:isPlainGET:referrer:));
/// Asks the app to handle a requested tab or window before Alloy loads it in place. Chromium encodes the click's modifiers in `disposition`; `userGesture` and `referrer` are the values CEF gives the navigation. Return NO once the app handles it.
- (BOOL)cefBrowserShouldOpenURL:(NSString *)url disposition:(ARCHCEFPopupDisposition)disposition userGesture:(BOOL)userGesture referrer:(ARCHCEFReferrer *)referrer;
/// Reports that the browser closed, or that its page closed itself with `window.close()` while one of its downloads needs the browser. The browser then stays open, so the download goes on, until `close` or `tryCloseWithCompletion:`.
- (void)cefBrowserDidClose;
/// Asks whether a download from `url` may start. `hasDocument` is false when the browser never showed a page.
- (BOOL)cefBrowserShouldDownloadURL:(NSString *)url hasDocument:(BOOL)hasDocument;
/// Asks for a download destination. Call `decision` with the full destination path, or with `nil` and `showDialog` to open the engine's Save As dialog.
- (void)cefBrowserDidStartDownload:(ARCHCEFDownload *)download
                     suggestedName:(NSString *)suggestedName
                          decision:(void (^)(NSString *_Nullable path, BOOL showDialog))decision;
- (void)cefBrowserDidUpdateDownload:(ARCHCEFDownload *)download;
/// Asks whether `origin` may use `permissions`. One decision applies to every permission in the request.
- (void)cefBrowserDidRequestPermissions:(ARCHCEFPermission)permissions
                             fromOrigin:(NSString *)origin
                               decision:(void (^)(BOOL allow))decision;
/// Asks the app to show a page's `alert`, `confirm`, or `prompt`. `origin` is the origin of the frame that shows it, as CEF gives it, or empty. Call `completion` once with whether the user accepted and, for a prompt, the text.
- (void)cefBrowserRunDialog:(ARCHCEFDialogKind)kind
                     origin:(NSString *)origin
                    message:(NSString *)message
                defaultText:(NSString *)defaultText
                 completion:(void (^)(BOOL accepted, NSString *_Nullable text))completion;
/// Asks whether to leave a page whose `beforeunload` handler asks to stay. Call `completion` once.
- (void)cefBrowserRunLeavePageDialogWithCompletion:(void (^)(BOOL leave))completion;
/// The page's dialogs no longer apply, as after a navigation. Sheets still open for them should close.
- (void)cefBrowserDidResetDialogs;
/// Asks the app to show its panel for a file chooser CEF gives this browser, such as a page file input or a download's Save As. CEF shows no panel of its own.
/// CEF names no frame. It may also give this browser a chooser from a view without its own browser, such as an extension popup or docked DevTools, in the same window or the focused browser.
/// `acceptedTypes` holds lowercase MIME types and dotted extensions the page accepts, or is empty for any file.
/// `defaultPath` is the suggested path, often only a file name, or empty. `pageURL` is the main frame's committed address, not a pending navigation address.
/// Call `completion` once with chosen paths, or nil or an empty array to cancel. CEF cancels if the block is released unanswered.
- (void)cefBrowserRunFileChooser:(ARCHCEFFileChooserMode)mode
                      defaultPath:(NSString *)defaultPath
                    acceptedTypes:(NSArray<NSString *> *)acceptedTypes
                          pageURL:(NSString *)pageURL
                       completion:(void (^)(NSArray<NSString *> *_Nullable paths))completion;
/// Asks the app to show the page's context menu. The bridge calls this after CEF's current work returns, so CEF keeps running while the menu tracks. Call `completion` once after the menu closes; the bridge calls it itself if the browser closes first.
- (void)cefBrowserRunContextMenu:(ARCHCEFContextMenuParams *)params completion:(void (^)(void))completion;
/// Reports that the page's renderer process has exited. The page stays blank until it loads again.
- (void)cefBrowserRenderProcessDidTerminate;
/// Reports that the page asks for its browser to come to the front, as `window.focus()` does after a click on the page's notification or from the page's opener, and `WindowClient.focus()` from its service worker (an experimental CEF API of Arch's engine, VI.8): select the browser's tab and bring its window, and the app, forward.
- (void)cefBrowserDidRequestActivation;
/// Reports that the page entered or left fullscreen through the Fullscreen API. CEF has already sized the content; the app makes the window's transition and handles Escape.
- (void)cefBrowserDidChangeFullscreen:(BOOL)isFullscreen;
/// Reports whether any frame's media elements play sound that is not muted.
- (void)cefBrowserDidChangeAudible:(BOOL)isAudible;
/// Reports Chromium's own audible state of the page whenever it changes, on frameworks where `reportsAudibleState` is true. It counts every sound the page makes, which the media script's reports do not.
- (void)cefBrowserDidChangeEngineAudible:(BOOL)isAudible;
/// Main-thread measured frequency levels, 24 bytes from low to high frequency; empty data clears them.
- (void)cefBrowserDidChangeAudioSpectrum:(NSData *)bands;
/// Reports whether the page uses a video source, such as the camera, and an audio source, such as the microphone, whenever either changes (CEF's `OnMediaAccessChange`).
- (void)cefBrowserDidChangeMediaAccessWithVideo:(BOOL)hasVideoAccess audio:(BOOL)hasAudioAccess NS_SWIFT_NAME(cefBrowserDidChangeMediaAccess(video:audio:));
/// Reports a frame's media whenever it changes: the dictionary the media script writes, or nil once the frame has no media that played sound or its document went away.
- (void)cefBrowserDidChangeMedia:(nullable NSDictionary<NSString *, id> *)media frame:(NSString *)frameIdentifier;
/// Reports the view that the developer tools fill once they open. The view stays the same until `cefBrowserDevToolsDidClose`; the app may move it between superviews and windows.
- (void)cefBrowserDevToolsDidOpenView:(NSView *)view;
/// Reports that the developer tools closed. When they close on their own, their front-end has already left the view that `cefBrowserDevToolsDidOpenView:` reported; when the browser closes first, CEF takes it out right after this call. Do not reuse the view: new tools open in a new one.
- (void)cefBrowserDevToolsDidClose;
/// Asks the app to show an `alert`, `confirm`, or `prompt` of the browser's developer tools, apart from the page's dialogs: both can wait at once, and a navigation of the page ends neither. Call `completion` once with whether the user accepted and, for a prompt, the text; releasing the block unanswered declines. Sent only with an engine that has `ARCH_CEF_DEVTOOLS_JSDIALOG_API`; with an older one Chromium shows its own dialog.
- (void)cefBrowserRunDevToolsDialog:(ARCHCEFDialogKind)kind
                            message:(NSString *)message
                        defaultText:(NSString *)defaultText
                         completion:(void (^)(BOOL accepted, NSString *_Nullable text))completion;
/// The developer tools' dialog ended without an answer, as when they closed. Its card should close.
- (void)cefBrowserDidCancelDevToolsDialog;
/// Asks the app to show its panel for a file chooser of the browser's developer tools, as `cefBrowserRunFileChooser:` does for the page's. Sent only with an engine that has `ARCH_CEF_DEVTOOLS_FILE_DIALOG_API`; with an older one the tools' choosers come as the page's.
- (void)cefBrowserRunDevToolsFileChooser:(ARCHCEFFileChooserMode)mode
                              defaultPath:(NSString *)defaultPath
                            acceptedTypes:(NSArray<NSString *> *)acceptedTypes
                               completion:(void (^)(NSArray<NSString *> *_Nullable paths))completion;
/// Asks whether the browser's developer tools may read and write the files in the folder at `path`, which the user chose or dropped there, or the page named. Call `decision` once; releasing the block unanswered denies. The browser's profile remembers an allowed folder until the tools remove it. Sent only with an engine that has `ARCH_CEF_DEVTOOLS_DIRECTORY_ACCESS_API`; an older one denies every folder.
- (void)cefBrowserDevToolsDidRequestAccessToFolder:(NSString *)path decision:(void (^)(BOOL allow))decision NS_SWIFT_NAME(cefBrowserDevToolsDidRequestAccess(toFolder:decision:));
/// Reports that the browser's developer tools ask to show a certificate: its DER encoding, then its issuers'. Sent only with an engine that has `ARCH_CEF_DEVTOOLS_IN_VIEW_CERTIFICATE_API`.
- (void)cefBrowserDevToolsDidRequestCertificateViewer:(NSArray<NSData *> *)certificates NS_SWIFT_NAME(cefBrowserDevToolsDidRequestCertificateViewer(_:));
/// Reports that a video of the page entered picture in picture, which Chromium's own window then does not show. `naturalSize` is the video's size in pixels. `sourceRect` is where the page showed the video, in points from the top left of the browser's view; for a video in a frame of another site's process, it is relative to that frame. Frames follow until `cefBrowserDidStopPictureInPicture`. Another video of the page that enters picture in picture meanwhile takes the first one's place without a new report.
- (void)cefBrowserDidStartPictureInPictureWithNaturalSize:(NSSize)naturalSize sourceRect:(NSRect)sourceRect NS_SWIFT_NAME(cefBrowserDidStartPictureInPicture(naturalSize:sourceRect:));
/// Reports a frame of the video in picture in picture: an IOSurface in BGRA, of which only `contentRect`, in pixels from the surface's top left, holds the video. The surface keeps its contents until three later frames have arrived or `cefBrowserDidStopPictureInPicture` has returned, so it can be displayed without a copy. Retain it to use it after this call.
- (void)cefBrowserDidReceivePictureInPictureFrame:(IOSurfaceRef)surface contentRect:(NSRect)contentRect NS_SWIFT_NAME(cefBrowserDidReceivePictureInPictureFrame(_:contentRect:));
/// Reports whether the video in picture in picture plays, right after its start and whenever that changes. `canPlayPause` is NO when the page offers no play or pause control for the video, as for a camera stream.
- (void)cefBrowserDidChangePictureInPicturePlaying:(BOOL)playing canPlayPause:(BOOL)canPlayPause NS_SWIFT_NAME(cefBrowserDidChangePictureInPicturePlaying(_:canPlayPause:));
/// Reports that picture in picture ended, for any reason: the page ended it, navigated, crashed, or closed, another tab's video took its place, or the app called `closePictureInPicturePausingVideo:`. No frames follow.
- (void)cefBrowserDidStopPictureInPicture;
/// Asks for a user name and password for a server or proxy that requires HTTP authentication. `scheme` is lowercase, such as `basic` or `digest`. Call `completion` once, with a nil user name to cancel.
- (void)cefBrowserDidReceiveAuthenticationChallengeForHost:(NSString *)host
                                                       port:(int)port
                                                      realm:(NSString *)realm
                                                     scheme:(NSString *)scheme
                                                  originURL:(NSString *)originURL
                                                    isProxy:(BOOL)isProxy
                                                 completion:(void (^)(NSString *_Nullable user, NSString *_Nullable password))completion;
/// Shows a step of the page's passkey request in place of Chromium's dialog, replacing the request's step shown before, and returns YES; NO leaves this step and the rest of the request to Chromium's dialog. Only a distribution with Arch's passkey handler calls this.
- (BOOL)cefBrowserShowPasskeyStep:(ARCHCEFPasskeyStep *)step NS_SWIFT_NAME(cefBrowserShowPasskeyStep(_:));
/// Reports that the passkey request has no step for the app to show anymore: it finished, was canceled, or went to Chromium's dialog.
- (void)cefBrowserDidEndPasskeyRequest;
/// Shows a step of the page's federated sign-in request (FedCM), replacing the request's step shown before, and returns YES; NO ends the request with an error. Only a distribution with Arch's identity handler calls this.
- (BOOL)cefBrowserShowSignInStep:(ARCHCEFSignInStep *)step NS_SWIFT_NAME(cefBrowserShowSignInStep(_:));
/// Reports that the federated sign-in request has no step for the app to show anymore: it finished or was canceled.
- (void)cefBrowserDidEndSignInRequest;
/// Asks for a popup that shows the identity provider's page at `url` for the page's federated sign-in request: return YES and call `completion` once with a new browser in this browser's request context that the app shows as a popup, or with nil; NO opens none. The bridge loads the page once CEF has created the browser, and closes it when the request does.
- (BOOL)cefBrowserOpenSignInPopupAtURL:(NSString *)url completion:(void (^)(ARCHCEFBrowser *_Nullable popup))completion NS_SWIFT_NAME(cefBrowserOpenSignInPopup(atURL:completion:));
/// Reports a value, as JSON text, that a page script sent through the channel of `world` from the frame whose document is at `frameURL`. Call `reply` with the reply's JSON text, or nil for none; the first call settles the script's promise.
- (void)cefBrowserDidReceivePageScriptMessage:(NSString *)json
                                        world:(NSString *)world
                                     frameURL:(NSString *)frameURL
                                  isMainFrame:(BOOL)isMainFrame
                                        reply:(void (^)(NSString *_Nullable json))reply;
@optional
/// Reports an event of the DevTools session that `callDevToolsMethod:params:completion:` and the other DevTools protocol calls of this browser share, such as `Runtime.bindingCalled` for a binding the session added, with the event's parameters.
- (void)cefBrowserDidReceiveDevToolsEvent:(NSString *)method params:(NSDictionary<NSString *, id> *)params NS_SWIFT_NAME(cefBrowserDidReceiveDevToolsEvent(_:params:));
@end

@interface ARCHCEFRuntime : NSObject
/// Loads the framework from `frameworkPath` and initializes CEF. The main run loop drives CEF's external message pump. `acceptLanguageList` is the comma-separated languages every profile's pages see in `Accept-Language` and `navigator.languages`, and `locale` the language of Chromium's own text; empty values leave CEF's `en-US`. `keychainService` and `keychainAccount` name the login keychain's generic password item from which Chromium derives the key that encrypts cookies and other saved secrets; the browser process alone reads it, and creates it when it is missing.
+ (BOOL)initializeWithFrameworkPath:(NSString *)frameworkPath
                         helperPath:(nullable NSString *)helperPath
                          cachePath:(NSString *)cachePath
                 acceptLanguageList:(NSString *)acceptLanguageList
                             locale:(NSString *)locale
                    keychainService:(NSString *)keychainService
                    keychainAccount:(NSString *)keychainAccount;
+ (BOOL)isInitialized;
/// Whether the main thread is running CEF's work from the message pump, as when a key that a page leaves unhandled reaches the main menu.
@property (class, nonatomic, readonly) BOOL isRunningWork;
/// Closes every browser, runs CEF's work for up to two seconds while they close, and shuts CEF down. It runs by itself at `NSApplicationWillTerminateNotification`, once the quit is certain.
+ (void)shutdown;
/// The version of the CEF distribution the bridge builds with, which the framework must match: the `CEF_VERSION` that `scripts/setup_cef.sh` pins.
@property (class, nonatomic, readonly, copy) NSString *cefVersion;
/// Whether the engine runs a browser's `devToolsFrontendScript`: Arch's engine API for it (`ARCH_CEF_DEVTOOLS_IN_VIEW_SCRIPT_API`) was in the distribution the bridge built with.
@property (class, nonatomic, readonly) BOOL runsDevToolsFrontendScript;
/// Whether developer tools shown in a client view have a transparent base background, so the view behind them shows where the front-end paints none of its own: Arch's engine change for it (`ARCH_CEF_DEVTOOLS_IN_VIEW_TRANSPARENT`) was in the distribution the bridge built with.
@property (class, nonatomic, readonly) BOOL showsViewBehindDevTools;
/// Builds the accessibility tree of every browser, now and as browsers open, or stops building it. Assistive apps then read Chromium pages as they read WebKit ones; the tree costs memory and time on every page.
+ (void)setAccessibilityEnabled:(BOOL)enabled;
/// Helper process entry point. Returns the process exit code.
+ (int)runHelperWithArgc:(int)argc argv:(char *_Nonnull *_Nonnull)argv;
@end

/// One browser embedded as a child of `parentView`. CEF adds its own view inside `parentView`. Each popup a page opens is a browser of its own, which the bridge makes and the opener's delegate adopts through `cefBrowserDidOpenPopup:targetURL:disposition:isUserInitiatedLink:userGesture:`.
///
/// CEF creates and closes a browser on later tasks. The bridge keeps the object, and with it `parentView` and the view CEF adds, from creation until CEF has created the browser, and from `close` or `tryCloseWithCompletion:` until CEF has closed it, so the app may release the object at any time. Releasing an open browser that the app did not close closes it. CEF never closes the window that shows the browser.
@interface ARCHCEFBrowser : NSObject
/// Creates the browser in `requestContext`, whose profile the page loads in. The renderer runs `pageScripts` from the first document on.
- (instancetype)initWithParentView:(NSView *)parentView
                               url:(NSString *)url
                    requestContext:(ARCHCEFRequestContext *)requestContext
                       pageScripts:(NSArray<ARCHCEFPageScript *> *)pageScripts
                          delegate:(id<ARCHCEFBrowserDelegate>)delegate;
/// Creates the browser as above, and with a `referrer` it loads `url` with that referrer as its first navigation, from the browser process, so that the request's `Referer` and the new page's `document.referrer` are what the link's own page would have sent.
- (instancetype)initWithParentView:(NSView *)parentView
                               url:(NSString *)url
                          referrer:(nullable ARCHCEFReferrer *)referrer
                    requestContext:(ARCHCEFRequestContext *)requestContext
                       pageScripts:(NSArray<ARCHCEFPageScript *> *)pageScripts
                          delegate:(id<ARCHCEFBrowserDelegate>)delegate;
/// Creates the browser as above, and every one of its documents takes `userStyleSheets`, the sources of style sheets of the user origin in order, from the first one on, where the engine has user style sheets (`supportsUserStyleSheets`).
- (instancetype)initWithParentView:(NSView *)parentView
                               url:(NSString *)url
                          referrer:(nullable ARCHCEFReferrer *)referrer
                    requestContext:(ARCHCEFRequestContext *)requestContext
                       pageScripts:(NSArray<ARCHCEFPageScript *> *)pageScripts
                   userStyleSheets:(NSArray<NSString *> *)userStyleSheets
                          delegate:(id<ARCHCEFBrowserDelegate>)delegate;
/// Whether the engine the bridge was built with inserts user style sheets (`CefFrame::InsertUserStyleSheet`, Arch's engine change behind `ARCH_CEF_USER_STYLE_SHEET_API`). Without it, `setUserStyleSheets:` keeps the sheets and sends the renderers nothing.
@property (class, nonatomic, readonly) BOOL supportsUserStyleSheets;
/// Whether the pages' form controls, focus rings, classic scroll bars, and dark background take the look of the system's web engine, YES at first, or Chromium's own. The open pages change in place, and a popup starts with its opener's value. Does nothing with an engine without `ARCH_CEF_SYSTEM_FORM_CONTROLS_API`, which draws Chromium's own.
@property (nonatomic) BOOL usesSystemFormControls;
/// The delegate given at creation. A popup has none until its opener's delegate adopts it.
@property (nonatomic, weak, nullable) id<ARCHCEFBrowserDelegate> delegate;
/// The view that the browser's view fills: the one given at creation or, for a popup, a container of its opener's size.
@property (nonatomic, readonly) NSView *parentView;
@property (nonatomic, readonly, nullable) NSView *browserView;
/// Whether a download this browser started is still in progress or interrupted, and not cancelled by the app. CEF stops reporting such downloads when the browser closes, so the bridge then cancels them, and only this browser can resume an interrupted one.
@property (nonatomic, readonly) BOOL hasDownloadsInProgress;
@property (nonatomic, readonly) BOOL isLoading;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
/// The back-forward list, oldest first, read from CEF on each access.
@property (nonatomic, readonly) NSArray<ARCHCEFNavigationEntry *> *navigationEntries;
/// The current page's index in `navigationEntries`, or -1 without pages.
@property (nonatomic, readonly) NSInteger currentNavigationEntryIndex;
@property (nonatomic, readonly, copy) NSString *currentURL;
@property (nonatomic, readonly, copy) NSString *title;
/// Chromium's zoom level: 0 is the default size; each level scales the page by 1.2.
@property (nonatomic) double zoomLevel;
/// Mutes this browser's output without changing its pages' media-element state. Kept while CEF creates the browser.
@property (nonatomic) BOOL audioMuted;
/// Whether this framework reports Chromium's own audible state (`cefBrowserDidChangeEngineAudible:`).
@property (nonatomic, readonly) BOOL reportsAudibleState;
/// Whether this framework provides a passive audio observer that preserves the page's output.
@property (nonatomic, readonly) BOOL canObserveAudioSpectrum;
/// Measures audio only while a visible interface observes it. No effect on frameworks without support.
@property (nonatomic) BOOL audioSpectrumEnabled;
- (void)loadURL:(NSString *)url;
- (void)reload;
- (void)reloadIgnoringCache;
- (void)stopLoading;
/// Starts a download in this browser's request context.
- (void)startDownloadWithURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
/// Evaluates `script` in the main frame's page world and passes the string it evaluates to. CEF's `ExecuteJavaScript` returns nothing, so the page's renderer process runs the script and replies with a process message. Passes nil when the frame has no script context, the script throws or returns another type, the page's process quits, the browser goes, or no reply comes within ten seconds. Calls `completion` once on the main thread.
- (void)evaluateScript:(NSString *)script completion:(void (^)(NSString *_Nullable result))completion;
/// Replaces the page scripts, from each frame's next document on. The renderer processes of the browser's frames get them at once, and each frame created after the change gets them as well. In a renderer process that had none of the browser's frames, such as after a cross-site navigation, the first document starts with the scripts the browser was created with, because CEF does not order the message before it; the helper then runs the scripts that document missed when the message comes.
- (void)setPageScripts:(NSArray<ARCHCEFPageScript *> *)pageScripts;
/// Replaces the user style sheets, the sources in order, of every document: the renderer of each frame replaces them in its current document at once, and each later document starts with them. A frame's first document in a renderer process that had none of the browser's frames starts with the sheets the browser was created with and takes the current ones when the message comes, as page scripts do.
- (void)setUserStyleSheets:(NSArray<NSString *> *)userStyleSheets;
/// Replaces the rules that the browser process applies to the browser's requests, from the next request on; an empty list removes them. With no rules, requests pass without a handler. Requests that a worker without a tab sends, such as a service worker's, follow the rules of the browsers in the same storage whose main frame's document has the worker's origin.
- (void)setRequestRules:(NSArray<ARCHCEFRequestRule *> *)rules;
/// The requests that the request rules matched since the main frame's current document committed, oldest first, at most the last 500, each once it has finished; `clear` empties the list after reading.
- (NSArray<ARCHCEFRequestRecord *> *)requestRecordsClearing:(BOOL)clear NS_SWIFT_NAME(requestRecords(clearing:));
/// Calls a JavaScript function expression with the channel of `world` in the main frame's current document, opening one there if the world has none. Calls `completion` once on the main thread with whether the function ran without throwing and the string it returned, or with NO when the frame has no script context, the page's process quits, the browser goes, or no reply comes within ten seconds.
- (void)callPageScriptFunction:(NSString *)function
                       inWorld:(NSString *)world
                    completion:(void (^)(BOOL succeeded, NSString *_Nullable result))completion NS_SWIFT_NAME(callPageScriptFunction(_:inWorld:completion:));
/// The browser's frames other than its main frame, of every site and process; none before CEF has created the browser.
@property (nonatomic, readonly) NSArray<ARCHCEFFrame *> *subframes;
/// Calls a function expression as `callPageScriptFunction:inWorld:completion:` does, in the current document of the frame that `frameIdentifier` names, whatever its site and process. Calls `completion` with NO when no such frame exists.
- (void)callPageScriptFunction:(NSString *)function
                       inWorld:(NSString *)world
                         frame:(NSString *)frameIdentifier
                    completion:(void (^)(BOOL succeeded, NSString *_Nullable result))completion NS_SWIFT_NAME(callPageScriptFunction(_:inWorld:frame:completion:));
/// Delivers a value, as JSON text, to the listeners of a world's channel in the main frame's current document.
- (void)postPageScriptMessage:(NSString *)json toWorld:(NSString *)world NS_SWIFT_NAME(postPageScriptMessage(_:toWorld:));
/// Sends a media action to the frame that reported media through `cefBrowserDidChangeMedia:frame:`. Nothing happens once the frame is gone.
- (void)performMediaAction:(ARCHCEFMediaAction)action inFrame:(NSString *)frameIdentifier NS_SWIFT_NAME(performMediaAction(_:inFrame:));
/// Plays or pauses the video in picture in picture, through the page's Media Session handler when it has one. Does nothing while no video of the page is in picture in picture.
- (void)setPictureInPicturePlaying:(BOOL)playing;
/// Ends picture in picture for the page's video. `pause` pauses the video, as closing the window does; pass NO when the user returns to the page. CEF reports the end through `cefBrowserDidStopPictureInPicture` before this returns. Does nothing while no video of the page is in picture in picture.
- (void)closePictureInPicturePausingVideo:(BOOL)pause NS_SWIFT_NAME(closePictureInPicture(pausingVideo:));
/// Evaluates an expression with user activation in an isolated world of the main frame, whose functions the page cannot replace, and waits for its boolean result.
- (void)evaluateInIsolatedWorldWithUserGesture:(NSString *)script completion:(void (^)(BOOL))completion;
- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext;
/// Ends the search and leaves the active match selected.
- (void)stopFinding;
/// Renders the current page as PDF data on the system's default paper size. Passes `nil` if printing fails or no browser exists.
- (void)printToPDFWithCompletion:(void (^)(NSData *_Nullable data))completion;
/// Draws the page at `scale` of its size for this browser alone, through the DevTools protocol's `Emulation.setDeviceMetricsOverride`: the page lays out in a viewport of `width` by `height` CSS pixels, which the view shows at `scale`, apart from the zoom level that Chromium keeps for the page's host and shares with that host's other pages. The first call attaches a DevTools client, as a capture does. Pass the view's size divided by `scale`, and call again after each change in the view's size.
- (void)setPageScale:(double)scale width:(double)width height:(double)height NS_SWIFT_NAME(setPageScale(_:width:height:));
/// Ends `setPageScale:width:height:` through `Emulation.clearDeviceMetricsOverride`, then calls `completion` on the main thread. A capture still running when it ends puts the emulated viewport it found back as it finishes, so end it only once no capture runs.
- (void)clearPageScaleWithCompletion:(void (^)(void))completion NS_SWIFT_NAME(clearPageScale(completion:));
/// Sends the DevTools protocol's `method` with `params`, a JSON object, through the browser's own DevTools client, which the first call attaches as `setPageScale:width:height:` does, and calls `completion` on the main thread with the result object, or nil when the method fails, the page's process quits, or the browser closes first.
- (void)callDevToolsMethod:(NSString *)method
                    params:(NSDictionary<NSString *, id> *)params
                completion:(void (^_Nullable)(NSDictionary *_Nullable result))completion NS_SWIFT_NAME(callDevToolsMethod(_:params:completion:));
/// Captures the page as PNG through the DevTools protocol. `beyondViewport` captures the whole scrollable page. Calls `completion` once on the main thread, with nil when the capture fails, the page's process quits, or the browser closes first. The first capture attaches a DevTools client that stays until the browser closes, so Chromium no longer times out the page's `beforeunload` handlers: once the page hangs, `tryCloseWithCompletion:` may never complete, and `close` still closes it.
- (void)captureScreenshotBeyondViewport:(BOOL)beyondViewport
                             completion:(void (^)(NSData *_Nullable pngData))completion NS_SWIFT_NAME(captureScreenshot(beyondViewport:completion:));
/// Captures this browser's developer tools, while they show in the view that `cefBrowserDevToolsDidOpenView:` reported, as PNG through the DevTools protocol: the page's DevTools client attaches to the tools' front-end, which marks itself with this browser's identifier, captures it, and detaches. Calls `completion` once on the main thread, with nil when the tools are closed or the front-end is not found or not captured.
- (void)captureDevToolsWithCompletion:(void (^)(NSData *_Nullable pngData))completion NS_SWIFT_NAME(captureDevTools(completion:));
/// Runs `script` in the front-end of this browser's developer tools, while they show in the view that `cefBrowserDevToolsDidOpenView:` reported, with the front-end's own privileges: the page's DevTools client attaches to the front-end as `captureDevToolsWithCompletion:` does, evaluates the script, and detaches. For what changes after the tools opened, such as the app's colors; `devToolsFrontendScript` covers a front-end that loads later. Calls `completion` once on the main thread, with NO when the tools are closed, the front-end is not found or has not run `devToolsFrontendScript` yet, or the script throws.
- (void)evaluateInDevToolsFrontend:(NSString *)script completion:(void (^)(BOOL succeeded))completion NS_SWIFT_NAME(evaluateInDevToolsFrontend(_:completion:));
/// Runs `script` in the tools' front-end as `evaluateInDevToolsFrontend:completion:` does, waits for a promise that it returns, and hands back the string it produced, which is how the app reads from the front-end. Calls `completion` once on the main thread with nil when the tools are closed, the front-end is not found, the script throws, or its value is not a string.
- (void)evaluateInDevToolsFrontend:(NSString *)script returningString:(void (^)(NSString *_Nullable value))completion NS_SWIFT_NAME(evaluateInDevToolsFrontend(_:returningString:));
/// Opens Chromium's developer tools for this browser inside a view that the bridge makes and reports through `cefBrowserDevToolsDidOpenView:`, or focuses the open tools. Does nothing while the tools close, from when `hasDevTools` turns NO until `cefBrowserDevToolsDidClose`.
/// JavaScript that runs in the front-end of this browser's developer tools each time the front-end's document has loaded, with the front-end's own privileges. Nil runs nothing. Each browser keeps its own, so a front-end that reloads gets the script its tools opened with.
@property (nonatomic, copy, nullable) NSString *devToolsFrontendScript;
- (void)showDevTools;
- (void)closeDevTools;
/// Whether this browser's developer tools are open. NO as soon as they start closing.
@property (nonatomic, readonly) BOOL hasDevTools;
/// Leaves the fullscreen the page entered. `willResize` tells CEF that leaving also resizes the view.
- (void)exitFullscreenWillResize:(BOOL)willResize NS_SWIFT_NAME(exitFullscreen(willResize:));
/// Closes the browser without running the page's `beforeunload` handlers. A close before CEF has created the browser takes effect once it has.
- (void)close;
/// Runs the page's `beforeunload` handlers, then closes the browser unless the user chooses to stay. `completion` reports which. Before CEF has created the browser, it reports closing at once and the browser closes once it is created.
- (void)tryCloseWithCompletion:(void (^)(BOOL closing))completion;
/// Loads the page at `index` in the back-forward list. Nothing happens for the current page, an index outside the list, or an entry whose URL is no longer `url`.
- (void)goToNavigationEntryAtIndex:(NSInteger)index url:(NSString *)url NS_SWIFT_NAME(goToNavigationEntry(at:url:));
/// Runs one edit command in the frame the last context menu opened on, or in the focused frame once that frame is gone.
- (void)performEditCommand:(ARCHCEFEditCommand)command NS_SWIFT_NAME(performEditCommand(_:));
/// Resolves the clicked media, including an overlay inside its player in the main frame, before showing the menu.
- (void)prepareContextMenuMedia:(ARCHCEFContextMenuParams *)params hitTestFunction:(NSString *)function completion:(void (^)(void))completion NS_SWIFT_NAME(prepareContextMenuMedia(_:hitTestFunction:completion:));
/// Reads the selected text of the frame under the click, in its isolated world, for the Services that AppKit adds to the menu, as WebKit's view offers its selection wherever the click is; CEF hands the selection only for a click on it. Calls `completion` once, outside CEF's work, as the menu needs, with the text, or with nil when there is none or after 300 milliseconds.
- (void)readContextMenuSelection:(ARCHCEFContextMenuParams *)params completion:(void (^)(NSString *_Nullable text))completion NS_SWIFT_NAME(readContextMenuSelection(_:completion:));
/// Calls a function expression with the node the menu opened on as `this` and `arguments` as its arguments, in that node's frame's isolated world with user activation, and passes the string it returns, or nil. The node is the file input that `readContextMenuSelection:completion:` found, or else the node at the click when this is called. It works after the menu closed, as Continuity Camera's image comes then. Calls `completion` once on the main thread.
- (void)callContextMenuNodeFunction:(NSString *)function arguments:(NSArray<NSString *> *)arguments params:(ARCHCEFContextMenuParams *)params
                         completion:(void (^)(NSString *_Nullable result))completion NS_SWIFT_NAME(callContextMenuNodeFunction(_:arguments:params:completion:));
/// Calls a function with the menu's original media node as `this`, in its frame's isolated world with user activation.
- (void)performContextMenuMediaFunction:(NSString *)function params:(ARCHCEFContextMenuParams *)params NS_SWIFT_NAME(performContextMenuMediaFunction(_:params:));
/// Reads the bytes of the image the menu opened on, for Copy Image. An `http` or `https` image is requested from the menu's frame (`CefFrame::CreateURLRequest`), with the frame's request context and its cookies, which usually takes the page's copy from the HTTP cache; a `blob` image is read in the clicked frame's isolated world. Calls `completion` once on the main thread with the bytes and their MIME type, or with nil for any other address or a failed read.
- (void)loadContextMenuImage:(ARCHCEFContextMenuParams *)params completion:(void (^)(NSData *_Nullable data, NSString *_Nullable mimeType))completion NS_SWIFT_NAME(loadContextMenuImage(_:completion:));
/// Replaces the selected misspelled word with `word`.
- (void)replaceMisspellingWithWord:(NSString *)word NS_SWIFT_NAME(replaceMisspelling(withWord:));
/// Call with YES right before the app shows its own context menu for the browser's view with `+[NSMenu popUpContextMenu:withEvent:forView:]`, and with NO right after the menu closes (an experimental CEF API of Arch's engine, VI.9). Meanwhile a focused password field gives the page's view a text input context, so that AppKit adds AutoFill to the menu, and the view offers the field's text to no service; input methods stay off in password fields at all other times. Returns whether the focused field is a password field or has been one. Before CEF has created the browser, it does nothing and returns NO.
- (BOOL)setContextMenuPasswordAutoFill:(BOOL)enabled NS_SWIFT_NAME(setContextMenuPasswordAutoFill(_:));
/// Input that reaches the page as the user's own, through `CefBrowserHost`'s input calls, which hand it to Chromium's input pipeline as AppKit's events go: points are in the browser view, in points from its top-left corner. Each method returns NO and sends nothing before CEF has created the browser or after it has closed. A key that the page leaves unhandled goes no further: unlike the user's keys, it never reaches the app's menus.
- (BOOL)sendMouseMoveTo:(NSPoint)point modifiers:(ARCHCEFInputModifiers)modifiers NS_SWIFT_NAME(sendMouseMove(to:modifiers:));
/// A press, with the primary button down, or a release of that button. `clickCount` counts the presses of a double or triple click from 1.
- (BOOL)sendMouseClickAt:(NSPoint)point mouseUp:(BOOL)mouseUp clickCount:(NSInteger)clickCount modifiers:(ARCHCEFInputModifiers)modifiers NS_SWIFT_NAME(sendMouseClick(at:mouseUp:clickCount:modifiers:));
/// A press of `button`, held until its release, or that release, as `sendMouseClickAt:…` sends one for the primary button. A press of the right button fires the page's `contextmenu` event, as on a Mac.
- (BOOL)sendMouseButton:(ARCHCEFMouseButton)button at:(NSPoint)point mouseUp:(BOOL)mouseUp clickCount:(NSInteger)clickCount modifiers:(ARCHCEFInputModifiers)modifiers NS_SWIFT_NAME(sendMouseButton(_:at:mouseUp:clickCount:modifiers:));
/// A pointer move with `button` held, for a drag between its press and its release.
- (BOOL)sendMouseDragTo:(NSPoint)point button:(ARCHCEFMouseButton)button modifiers:(ARCHCEFInputModifiers)modifiers NS_SWIFT_NAME(sendMouseDrag(to:button:modifiers:));
/// `deltaX` and `deltaY` are in points, signed as DOM's `WheelEvent`: positive values scroll right and down. CEF takes each as an `int`, so callers keep them within its range, as `EngineWheelTurn` does.
- (BOOL)sendMouseWheelAt:(NSPoint)point deltaX:(NSInteger)deltaX deltaY:(NSInteger)deltaY modifiers:(ARCHCEFInputModifiers)modifiers NS_SWIFT_NAME(sendMouseWheel(at:deltaX:deltaY:modifiers:));
/// `keyCode` is the macOS virtual key code, and the characters are AppKit's, one UTF-16 unit each; CEF builds an AppKit key event from them. A character event alone types its character as an input method's text does, with a keypress. A key down with Command that the page leaves unhandled runs the editing command that Chromium leaves to a Mac browser's menu, Select All, Copy, Cut, Paste, Undo, or Redo, in the focused frame; Chromium's page runs Bold, Italic, and Underline itself.
- (BOOL)sendKeyEvent:(ARCHCEFKeyEventKind)kind keyCode:(int)keyCode character:(unichar)character unmodifiedCharacter:(unichar)unmodifiedCharacter modifiers:(ARCHCEFInputModifiers)modifiers NS_SWIFT_NAME(sendKeyEvent(_:keyCode:character:unmodifiedCharacter:modifiers:));
/// Adds `word` to the profile's custom dictionary and to the system's spelling dictionary, which clears its marks in the page (`CefBrowserHost::AddWordToDictionary`).
- (void)addWordToDictionary:(NSString *)word NS_SWIFT_NAME(addWordToDictionary(_:));
@end

NS_ASSUME_NONNULL_END
