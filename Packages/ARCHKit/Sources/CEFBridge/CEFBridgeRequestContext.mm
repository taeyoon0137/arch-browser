// Chromium profiles: the cookies, site storage, and permission answers of each request context.
#import "CEFBridgeInternal.h"

#include <dispatch/dispatch.h>
#include <sys/stat.h>

#include <atomic>
#include <cerrno>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_cookie.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_values.h"

using namespace cef_bridge;

#pragma mark - Cookies

@implementation ARCHCEFCookie
@end

namespace {

NSDate *ToNSDate(const cef_basetime_t &time) {
    cef_time_t exploded;
    double seconds = 0;
    if (!cef_time_from_basetime(time, &exploded) || !cef_time_to_doublet(&exploded, &seconds)) {
        return nil;
    }
    return [NSDate dateWithTimeIntervalSince1970:seconds];
}

cef_basetime_t ToBaseTime(NSDate *date) {
    cef_time_t exploded;
    cef_basetime_t time = {};
    if (cef_time_from_doublet(date.timeIntervalSince1970, &exploded)) {
        cef_time_to_basetime(&exploded, &time);
    }
    return time;
}

ARCHCEFCookieSameSite ToBridgeSameSite(cef_cookie_same_site_t sameSite) {
    switch (sameSite) {
        case CEF_COOKIE_SAME_SITE_NO_RESTRICTION: return ARCHCEFCookieSameSiteNoRestriction;
        case CEF_COOKIE_SAME_SITE_LAX_MODE: return ARCHCEFCookieSameSiteLax;
        case CEF_COOKIE_SAME_SITE_STRICT_MODE: return ARCHCEFCookieSameSiteStrict;
        default: return ARCHCEFCookieSameSiteUnspecified;
    }
}

cef_cookie_same_site_t ToCefSameSite(ARCHCEFCookieSameSite sameSite) {
    switch (sameSite) {
        case ARCHCEFCookieSameSiteNoRestriction: return CEF_COOKIE_SAME_SITE_NO_RESTRICTION;
        case ARCHCEFCookieSameSiteLax: return CEF_COOKIE_SAME_SITE_LAX_MODE;
        case ARCHCEFCookieSameSiteStrict: return CEF_COOKIE_SAME_SITE_STRICT_MODE;
        case ARCHCEFCookieSameSiteUnspecified: return CEF_COOKIE_SAME_SITE_UNSPECIFIED;
    }
    return CEF_COOKIE_SAME_SITE_UNSPECIFIED;
}

ARCHCEFCookie *MakeBridgeCookie(const CefCookie &cookie) {
    ARCHCEFCookie *item = [[ARCHCEFCookie alloc] init];
    item.name = ToNSString(CefString(&cookie.name));
    item.value = ToNSString(CefString(&cookie.value));
    item.domain = ToNSString(CefString(&cookie.domain));
    item.path = ToNSString(CefString(&cookie.path));
    item.expires = cookie.has_expires ? ToNSDate(cookie.expires) : nil;
    item.secure = cookie.secure != 0;
    item.httpOnly = cookie.httponly != 0;
    item.sameSite = ToBridgeSameSite(cookie.same_site);
    return item;
}

// Collects cookies as CEF visits them and reports the list when CEF releases the visitor, which also happens when the store has no cookies or cannot be read.
class CookieCollector : public CefCookieVisitor {
  public:
    explicit CookieCollector(void (^completion)(NSArray<ARCHCEFCookie *> *)) : completion_([completion copy]), cookies_([NSMutableArray array]) {}

    ~CookieCollector() override {
        NSArray<ARCHCEFCookie *> *cookies = [cookies_ copy];
        void (^completion)(NSArray<ARCHCEFCookie *> *) = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cookies); });
    }

    bool Visit(const CefCookie &cookie, int count, int total, bool &deleteCookie) override {
        [cookies_ addObject:MakeBridgeCookie(cookie)];
        return true;
    }

  private:
    void (^completion_)(NSArray<ARCHCEFCookie *> *);
    NSMutableArray<ARCHCEFCookie *> *cookies_;
    IMPLEMENT_REFCOUNTING(CookieCollector);
};

// Counts down the cookie writes of one batch and reports once the last finishes.
class CookieBatchCallback : public CefSetCookieCallback {
  public:
    CookieBatchCallback(int count, void (^completion)(void)) : remaining_(count), completion_([completion copy]) {}

    void OnComplete(bool success) override { Finish(); }

    void Finish() {
        if (--remaining_ == 0) {
            void (^completion)(void) = completion_;
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    }

  private:
    std::atomic<int> remaining_;
    void (^completion_)(void);
    IMPLEMENT_REFCOUNTING(CookieBatchCallback);
};

CefCookie MakeCefCookie(ARCHCEFCookie *cookie) {
    CefCookie value;
    CefString(&value.name) = cookie.name.UTF8String;
    CefString(&value.value) = cookie.value.UTF8String;
    CefString(&value.domain) = cookie.domain.UTF8String;
    CefString(&value.path) = cookie.path.UTF8String;
    value.secure = cookie.secure;
    value.httponly = cookie.httpOnly;
    value.same_site = ToCefSameSite(cookie.sameSite);
    if (cookie.expires) {
        value.has_expires = true;
        value.expires = ToBaseTime(cookie.expires);
    }
    return value;
}

}  // namespace

#pragma mark - Site data

namespace {

// Reports once CEF releases it: after the flush it was given finishes, or at once when the flush cannot start.
class CookieFlushCallback : public CefCompletionCallback {
  public:
    explicit CookieFlushCallback(void (^completion)(void)) : completion_([completion copy]) {}

    ~CookieFlushCallback() override { dispatch_async(dispatch_get_main_queue(), completion_); }

    void OnComplete() override {}

  private:
    void (^completion_)(void);
    IMPLEMENT_REFCOUNTING(CookieFlushCallback);
};

// Deletes the cookies a test accepts as CEF visits them, and reports once CEF releases the visitor, which also happens when the store has no cookies or cannot be read.
class CookieDeleter : public CefCookieVisitor {
  public:
    CookieDeleter(BOOL (^test)(ARCHCEFCookie *), void (^completion)(void)) : test_([test copy]), completion_([completion copy]) {}

    // CEF releases the visitor inside its own call, so the report waits for the next turn of the main run loop.
    ~CookieDeleter() override { dispatch_async(dispatch_get_main_queue(), completion_); }

    bool Visit(const CefCookie &cookie, int count, int total, bool &deleteCookie) override {
        deleteCookie = test_(MakeBridgeCookie(cookie));
        return true;
    }

  private:
    BOOL (^test_)(ARCHCEFCookie *);
    void (^completion_)(void);
    IMPLEMENT_REFCOUNTING(CookieDeleter);
};

// The storage types of `Storage.clearDataForOrigin` that belong to an origin, leaving out cookies, which the cookie store deletes, and the shader cache, which Chromium clears for every site at once. Chromium ignores names it does not know.
const char kClearedStorageTypes[] =
    "file_systems,indexeddb,local_storage,websql,service_workers,cache_storage,interest_groups,shared_storage,storage_buckets";

// One DevTools protocol call: its method name and parameters.
using DevToolsCommand = std::pair<std::string, CefRefPtr<CefDictionaryValue>>;

// The `Storage.clearDataForOrigin` call for each origin.
std::vector<DevToolsCommand> StorageClearingCommands(NSArray<NSString *> *origins) {
    std::vector<DevToolsCommand> commands;
    for (NSString *origin in origins) {
        CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
        params->SetString("origin", origin.UTF8String);
        params->SetString("storageTypes", kClearedStorageTypes);
        commands.emplace_back("Storage.clearDataForOrigin", params);
    }
    return commands;
}

// Runs DevTools protocol calls in a hidden browser of its own, then closes that browser. A DevTools client stays attached to a browser until the browser closes, and an attached client keeps Chromium from timing out a hung page, so no tab makes the calls. The browser counts in `gUnshownBrowsers`, so that a quit meanwhile waits for the answers and the close.
class DevToolsCommandClient : public CefClient, public CefLifeSpanHandler, public CefDevToolsMessageObserver {
  public:
    DevToolsCommandClient(std::vector<DevToolsCommand> commands, NSView *parentView, void (^completion)(void))
        : commands_(std::move(commands)), parentView_(parentView), completion_([completion copy]) {}

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        gUnshownBrowsers++;
        browser_ = browser;
        CefRefPtr<CefBrowserHost> host = browser->GetHost();
        registration_ = host->AddDevToolsMessageObserver(this);
        // A call that fails can answer before `ExecuteDevToolsMethod` returns, so the answers count only once every call is sent.
        isSending_ = YES;
        for (const DevToolsCommand &command : commands_) {
            int messageID = host->ExecuteDevToolsMethod(0, command.first, command.second);
            if (messageID != 0) {
                [sent_ addObject:@(messageID)];
            }
        }
        isSending_ = NO;
        FinishIfAnswered();
    }

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success, const void *result, size_t result_size) override {
        [answered_ addObject:@(message_id)];
        FinishIfAnswered();
    }

    // Answers still pending when the agent detaches never arrive.
    void OnDevToolsAgentDetached(CefRefPtr<CefBrowser> browser) override { Finish(); }

    // The parent view is in no window. Returning false would ask CEF to close that window; the browser's view leaves its parent instead, and CEF finishes closing the browser once the view is released.
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        [CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle()) removeFromSuperview];
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        gUnshownBrowsers--;
        Finish();
        browser_ = nullptr;
        parentView_ = nil;
    }

  private:
    void FinishIfAnswered() {
        if (!isSending_ && [sent_ isSubsetOfSet:answered_]) {
            Finish();
        }
    }

    // Reports once and closes the browser. It runs on the next turn of the main run loop, outside CEF's callback.
    void Finish() {
        if (isFinished_) {
            return;
        }
        isFinished_ = YES;
        CefRefPtr<DevToolsCommandClient> client = this;
        dispatch_async(dispatch_get_main_queue(), ^{
            client->registration_ = nullptr;
            if (client->browser_) {
                client->browser_->GetHost()->CloseBrowser(true);
            }
            client->completion_();
        });
    }

    std::vector<DevToolsCommand> commands_;
    NSView *parentView_;
    void (^completion_)(void);
    CefRefPtr<CefBrowser> browser_;
    CefRefPtr<CefRegistration> registration_;
    NSMutableSet<NSNumber *> *sent_ = [NSMutableSet set];
    NSMutableSet<NSNumber *> *answered_ = [NSMutableSet set];
    BOOL isSending_ = NO;
    BOOL isFinished_ = NO;
    IMPLEMENT_REFCOUNTING(DevToolsCommandClient);
};

}  // namespace

#pragma mark - Request context

@interface ARCHCEFRequestContext ()
/// Creates the object before CEF has a context for it.
- (instancetype)initWithoutContext;
/// Creates independent storage at the validated profile path, or in memory for an empty path.
- (nullable instancetype)initWithProfilePath:(NSString *)profile;
/// Runs the calls that waited for Chromium to initialize the context, in order. Later calls run at once.
- (void)runWaitingCalls;
/// Asks the delegate for the tab that a service worker of the context asks for, and answers `callback` with it. Returns NO without a delegate, so that Chromium handles the request.
- (BOOL)handleOpenTabWithURL:(NSString *)url callback:(CefRefPtr<CefOpenTabCallback>)callback;
@end

namespace {

// Passes a service worker's request for a new tab, which `clients.openWindow()` makes after a click on its notification, to its context object. CEF calls it on the UI thread, which is the main thread, with the handler of a context that shares the worker's storage.
class TabRequestHandler : public CefRequestContextHandler {
  public:
    explicit TabRequestHandler(ARCHCEFRequestContext *owner) : owner_(owner), memoryKey_([owner rulesMemoryKey]) {}

    bool OnOpenTab(CefRefPtr<CefRequestContext> request_context, const CefString &url, CefRefPtr<CefOpenTabCallback> callback) override {
        ARCHCEFRequestContext *owner = owner_;
        return owner && [owner handleOpenTabWithURL:ToNSString(url) callback:callback];
    }

    // CEF calls it on the UI thread once the context has initialized, so its storage key is read there and the IO thread reads only the key.
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> request_context) override {
        NSString *key = RequestRulesStorageKey(request_context, memoryKey_);
        std::lock_guard<std::mutex> lock(storageKeyMutex_);
        storageKey_ = key;
    }

    // CEF asks the context's handler for a request only when no browser's handler took it, as for a request that a service worker or another worker without a tab sends. Such a request follows the request rules of the browsers that share the context's storage and show the worker's origin (`RequestRulesHandlerForWorker`). CEF calls this on the IO thread.
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                                                                   bool is_navigation, bool is_download, const CefString &request_initiator,
                                                                   bool &disable_default_handling) override {
        if (browser) {
            return nullptr;
        }
        NSString *key;
        {
            std::lock_guard<std::mutex> lock(storageKeyMutex_);
            key = storageKey_;
        }
        return key ? RequestRulesHandlerForWorker(key, request_initiator) : nullptr;
    }

  protected:
    __weak ARCHCEFRequestContext *owner_;

  private:
    /// The owner's key for storage in memory, read on the main thread when the handler is made.
    NSString *memoryKey_;
    std::mutex storageKeyMutex_;
    NSString *storageKey_ = nil;
};

// The handler of the context that shares the global context's storage, which has no handler of its own.
class SharedContextHandler : public TabRequestHandler {
  public:
    using TabRequestHandler::TabRequestHandler;

  private:
    IMPLEMENT_REFCOUNTING(SharedContextHandler);
};

// Tells its context object on the main queue once Chromium has initialized both the context and its cookie store, and passes the context's requests for new tabs on. CEF keeps the handler until every object of the context is gone.
class ContextReadiness : public TabRequestHandler, public CefCompletionCallback {
  public:
    explicit ContextReadiness(ARCHCEFRequestContext *owner) : TabRequestHandler(owner) {}

    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> request_context) override {
        TabRequestHandler::OnRequestContextInitialized(request_context);
        Arrive();
    }

    // The cookie manager calls it once its storage has initialized.
    void OnComplete() override { Arrive(); }

  private:
    void Arrive() {
        if (--remaining_ == 0) {
            __weak ARCHCEFRequestContext *owner = owner_;
            dispatch_async(dispatch_get_main_queue(), ^{ [owner runWaitingCalls]; });
        }
    }

    std::atomic<int> remaining_{2};
    IMPLEMENT_REFCOUNTING(ContextReadiness);
};

}  // namespace

@implementation ARCHCEFRequestContext {
    CefRefPtr<CefRequestContext> _context;
    /// For the global context, a context that shares its storage with a handler, which CEF asks for the storage's service workers.
    CefRefPtr<CefRequestContext> _handlerContext;
    CefRefPtr<CefCookieManager> _cookieManager;
    /// The key for the context's storage in memory (`rulesMemoryKey`), made in `initWithoutContext`, which every initializer calls, and never changed.
    NSString *_rulesMemoryKey;
    /// The calls made before Chromium reported the context and its cookie store initialized, oldest first. Nil once calls run at once.
    NSMutableArray<dispatch_block_t> *_waitingCalls;
}

+ (ARCHCEFRequestContext *)globalContext {
    static ARCHCEFRequestContext *globalContext;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ globalContext = [[ARCHCEFRequestContext alloc] initWithoutContext]; });
    return globalContext;
}

- (instancetype)initWithoutContext {
    self = [super init];
    if (self) {
        // Made once here and only read afterwards, so any thread may read it.
        _rulesMemoryKey = [@"memory:" stringByAppendingString:NSUUID.UUID.UUIDString];
        [gRequestContexts addObject:self];
    }
    return self;
}

- (instancetype)initWithCachePath:(NSString *)cachePath {
    // The Persona directory may not exist yet. Resolve its existing parent, which can have several macOS path spellings.
    if (!gInitialized || !cachePath.isAbsolutePath || [cachePath.pathComponents containsObject:@".."] ||
        [cachePath.pathComponents containsObject:@"."] ||
        ![CanonicalCacheDirectory(cachePath.stringByDeletingLastPathComponent) isEqualToString:gRootCachePath]) {
        return nil;
    }
    NSString *profile = [gRootCachePath stringByAppendingPathComponent:cachePath.lastPathComponent];
    struct stat info;
    if (lstat(profile.fileSystemRepresentation, &info) == 0) {
        // An existing profile must be the directory itself. Do not follow a link to another profile.
        if (!S_ISDIR(info.st_mode)) {
            return nil;
        }
    } else if (errno != ENOENT) {
        return nil;
    }
    return [self initWithProfilePath:profile];
}

+ (instancetype)createEphemeralContext {
    if (!gInitialized) {
        return nil;
    }
    return [[self alloc] initWithProfilePath:@""];
}

+ (instancetype)createOffTheRecordContextOf:(ARCHCEFRequestContext *)parent {
    CefRefPtr<CefRequestContext> parentContext = parent.cefContext;
    if (!gInitialized || !parentContext) {
        return nil;
    }
    ARCHCEFRequestContext *context = [[self alloc] initWithoutContext];
    if (!context) {
        return nil;
    }
    context->_waitingCalls = [NSMutableArray array];
    // A new off-the-record profile of the parent's profile, kept in memory like a profile with an empty cache path. Never uses the parent's own storage.
    CefRefPtr<ContextReadiness> readiness = new ContextReadiness(context);
    context->_context = CefRequestContext::CreateOffTheRecordContext(parentContext, readiness);
    if (!context->_context) {
        return nil;
    }
    context->_cookieManager = context->_context->GetCookieManager(readiness);
    return context;
}

- (instancetype)initWithProfilePath:(NSString *)profile {
    self = [self initWithoutContext];
    if (!self) {
        return nil;
    }
    _waitingCalls = [NSMutableArray array];
    // An empty cache path creates an independent in-memory profile. Never use the global context for private storage.
    CefRequestContextSettings settings;
    CefString(&settings.cache_path) = profile.UTF8String;
    CefRefPtr<ContextReadiness> readiness = new ContextReadiness(self);
    _context = CefRequestContext::CreateContext(settings, readiness);
    if (!_context) {
        return nil;
    }
    _cookieManager = _context->GetCookieManager(readiness);
    return self;
}

- (void)attachContext:(CefRefPtr<CefRequestContext>)context {
    _context = context;
    _cookieManager = context ? context->GetCookieManager(nullptr) : nullptr;
}

- (void)attachHandlerContext {
    if (gInitialized && _context && !_handlerContext) {
        _handlerContext = CefRequestContext::CreateContext(_context, new SharedContextHandler(self));
    }
}

- (void)detachContext {
    _cookieManager = nullptr;
    _handlerContext = nullptr;
    _context = nullptr;
    [self runWaitingCalls];
    [self detachExtensions];
}

- (void)runWaitingCalls {
    NSArray<dispatch_block_t> *calls = _waitingCalls;
    _waitingCalls = nil;
    for (dispatch_block_t call in calls) {
        call();
    }
}

- (void)whenReady:(dispatch_block_t)call {
    if (_waitingCalls) {
        [_waitingCalls addObject:[call copy]];
    } else {
        call();
    }
}

- (CefRefPtr<CefRequestContext>)cefContext {
    return _context;
}

- (NSString *)rulesMemoryKey {
    return _rulesMemoryKey;
}

- (BOOL)handleOpenTabWithURL:(NSString *)url callback:(CefRefPtr<CefOpenTabCallback>)callback {
    id<ARCHCEFRequestContextDelegate> delegate = _delegate;
    if (!delegate || !gInitialized) {
        return NO;
    }
    CefRefPtr<CefOpenTabCallback> answer = callback;
    __block BOOL answered = NO;
    return [delegate cefRequestContextOpenTabWithURL:url
                                          completion:^(ARCHCEFBrowser *browser) {
                                              if (answered) {
                                                  return;
                                              }
                                              answered = YES;
                                              if (browser) {
                                                  [browser continueOpenTab:answer];
                                              } else {
                                                  answer->Continue(nullptr);
                                              }
                                          }];
}

- (void)visitAllCookies:(void (^)(NSArray<ARCHCEFCookie *> *))completion {
    [self whenReady:^{
        CefRefPtr<CookieCollector> collector = new CookieCollector(completion);
        if (self->_cookieManager) {
            self->_cookieManager->VisitAllCookies(collector);
        }
    }];
}

- (void)setCookies:(NSArray<ARCHCEFCookie *> *)cookies forURLs:(NSArray<NSString *> *)urls completion:(void (^)(void))completion {
    [self whenReady:^{
        NSUInteger count = MIN(cookies.count, urls.count);
        if (!self->_cookieManager || count == 0) {
            dispatch_async(dispatch_get_main_queue(), completion);
            return;
        }
        CefRefPtr<CookieBatchCallback> callback = new CookieBatchCallback((int)count, completion);
        for (NSUInteger index = 0; index < count; index++) {
            // A cookie CEF refuses never calls back, so it counts as finished at once.
            if (!self->_cookieManager->SetCookie(CefString(urls[index].UTF8String), MakeCefCookie(cookies[index]), callback)) {
                callback->Finish();
            }
        }
    }];
}

/// Writes the cookie store to disk, then calls `completion` once on the main thread.
- (void)flushCookiesWithCompletion:(void (^)(void))completion {
    CefRefPtr<CookieFlushCallback> callback = new CookieFlushCallback(completion);
    if (_cookieManager) {
        _cookieManager->FlushStore(callback);
    }
}

- (void)deleteCookiesPassingTest:(BOOL (^)(ARCHCEFCookie *))test completion:(void (^)(void))completion {
    [self whenReady:^{
        // The flush of the store the deleter visited runs after the deletions, so its end reports them applied.
        CefRefPtr<CookieDeleter> deleter = new CookieDeleter(test, ^{ [self flushCookiesWithCompletion:completion]; });
        if (self->_cookieManager) {
            self->_cookieManager->VisitAllCookies(deleter);
        }
    }];
}

- (void)clearStorageForOrigins:(NSArray<NSString *> *)origins completion:(void (^)(void))completion {
    if (origins.count == 0) {
        dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    NSArray<NSString *> *copied = [origins copy];
    [self runDevToolsCommands:^{ return StorageClearingCommands(copied); } completion:completion];
}

- (void)clearHTTPCacheWithCompletion:(void (^)(void))completion {
    [self runDevToolsCommands:^{
        return std::vector<DevToolsCommand>{{"Network.clearBrowserCache", CefDictionaryValue::Create()}};
    } completion:completion];
}

- (void)clearHTTPAuthCredentialsWithCompletion:(void (^)(void))completion {
    [self whenReady:^{
        // The callback reports once CEF releases it, after the cache is empty, or at once when the context has no network context to clear.
        CefRefPtr<CookieFlushCallback> callback = new CookieFlushCallback(completion);
        if (self->_context) {
            self->_context->ClearHttpAuthCredentials(callback);
        }
    }];
}

// Runs the commands in a hidden browser of this context once it is ready.
- (void)runDevToolsCommands:(std::vector<DevToolsCommand> (^)(void))makeCommands completion:(void (^)(void))completion {
    [self whenReady:^{
        if (!self->_context) {
            dispatch_async(dispatch_get_main_queue(), completion);
            return;
        }
        // The browser needs a parent view, which stays out of every window and holds the browser's view until it closes.
        NSView *parentView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
        CefRefPtr<DevToolsCommandClient> client = new DevToolsCommandClient(makeCommands(), parentView, completion);
        CefWindowInfo windowInfo;
        windowInfo.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(parentView), CefRect(0, 0, 1, 1));
        windowInfo.hidden = true;
        CefBrowserSettings settings;
        if (!CefBrowserHost::CreateBrowser(windowInfo, client, CefString("about:blank"), settings, nullptr, self->_context)) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    }];
}

- (void)setPermissionSetting:(ARCHCEFPermissionSetting)setting forPermissions:(ARCHCEFPermission)permissions origin:(NSString *)origin {
    [self whenReady:^{
        if (!self->_context) {
            return;
        }
        // The content settings in which the profile keeps each answer that the prompt (see `PermissionsFromPrompt`) gives, and the pop-up setting, which Chromium's popup blocker reads for windows opened without a gesture. Chromium's own default blocks them; the app sets each profile's default to allow, so every window reaches it, and blocks only on the sites the user blocks.
        struct Mapping {
            ARCHCEFPermission permission;
            cef_content_setting_types_t type;
        };
        static const Mapping kMappings[] = {
            {ARCHCEFPermissionCamera, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA},
            {ARCHCEFPermissionMicrophone, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC},
            {ARCHCEFPermissionGeolocation, CEF_CONTENT_SETTING_TYPE_GEOLOCATION},
            {ARCHCEFPermissionNotifications, CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS},
            {ARCHCEFPermissionClipboard, CEF_CONTENT_SETTING_TYPE_CLIPBOARD_READ_WRITE},
            {ARCHCEFPermissionMidi, CEF_CONTENT_SETTING_TYPE_MIDI_SYSEX},
            {ARCHCEFPermissionPopups, CEF_CONTENT_SETTING_TYPE_POPUPS},
        };
        cef_content_setting_values_t value = CEF_CONTENT_SETTING_VALUE_DEFAULT;
        if (setting == ARCHCEFPermissionSettingAllow) {
            value = CEF_CONTENT_SETTING_VALUE_ALLOW;
        } else if (setting == ARCHCEFPermissionSettingBlock) {
            value = CEF_CONTENT_SETTING_VALUE_BLOCK;
        }
        CefString url(origin.UTF8String);
        for (const Mapping &mapping : kMappings) {
            if (permissions & mapping.permission) {
                self->_context->SetContentSetting(url, url, mapping.type, value);
            }
        }
    }];
}

- (void)forgetIdentityProviderSignOutForCookieDomains:(NSArray<NSString *> *)cookieDomains {
    if (cookieDomains.count == 0) {
        return;
    }
    NSArray<NSString *> *domains = [cookieDomains copy];
    [self whenReady:^{
        if (!self->_context) {
            return;
        }
        // The profile keeps one record per provider origin under the content setting's preference, keyed `<origin pattern>,<secondary pattern>`, as `https://accounts.example:443,*`.
        CefRefPtr<CefValue> records = self->_context->GetPreference("profile.content_settings.exceptions.fedcm_idp_signin");
        if (!records || records->GetType() != VTYPE_DICTIONARY) {
            return;
        }
        CefDictionaryValue::KeyList keys;
        records->GetDictionary()->GetKeys(keys);
        // Chromium keeps the status as a granted object of the origin: `{"chosen-objects": [{"idp-origin": ..., "idp-signin-status": false}]}`. Removing the setting leaves the status unknown, which Chromium treats as before the provider ever answered.
        const cef_content_setting_types_t type = CEF_CONTENT_SETTING_TYPE_FEDERATED_IDENTITY_IDENTITY_PROVIDER_SIGNIN_STATUS;
        for (const CefString &key : keys) {
            NSString *pattern = [[NSString stringWithUTF8String:key.ToString().c_str()] componentsSeparatedByString:@","].firstObject;
            NSURLComponents *components = pattern ? [NSURLComponents componentsWithString:pattern] : nil;
            NSString *host = components.host.lowercaseString;
            if (![components.scheme isEqualToString:@"https"] || host.length == 0) {
                continue;
            }
            BOOL reached = NO;
            // A domain cookie, with its leading dot, reaches the domain and its subdomains; a host-only cookie reaches its host alone.
            for (NSString *domain in domains) {
                BOOL isDomainCookie = [domain hasPrefix:@"."];
                NSString *bare = isDomainCookie ? [domain substringFromIndex:1] : domain;
                if ([host isEqualToString:bare] || (isDomainCookie && [host hasSuffix:domain])) {
                    reached = YES;
                    break;
                }
            }
            if (!reached) {
                continue;
            }
            CefString url(pattern.UTF8String);
            CefRefPtr<CefValue> value = self->_context->GetWebsiteSetting(url, url, type);
            if (!value || value->GetType() != VTYPE_DICTIONARY) {
                continue;
            }
            CefRefPtr<CefListValue> objects = value->GetDictionary()->GetList("chosen-objects");
            bool signedOut = false;
            for (size_t index = 0; objects && index < objects->GetSize(); index++) {
                CefRefPtr<CefDictionaryValue> object = objects->GetDictionary(index);
                if (object && object->GetType("idp-signin-status") == VTYPE_BOOL && !object->GetBool("idp-signin-status")) {
                    signedOut = true;
                }
            }
            if (signedOut) {
                self->_context->SetWebsiteSetting(url, url, type, nullptr);
            }
        }
    }];
}

@end
