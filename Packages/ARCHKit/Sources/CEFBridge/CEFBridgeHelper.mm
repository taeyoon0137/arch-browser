// Runs in the helper's renderer processes. It adds the media script and the page script channels to each document, runs each browser's page scripts, inserts its user style sheets where the engine has them, and answers the browser's requests for values only a page's script can read.
#import "CEFBridgeInternal.h"

#include <algorithm>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_render_process_handler.h"
#include "include/cef_v8.h"
#include "include/cef_values.h"

using namespace cef_bridge;

namespace {

// Reports whether the document's media elements play sound, and describes the element that last played sound together with the page's Media Session metadata. It runs in the page's world before the page's scripts, so it records the page's action handlers as the page sets them and runs them for the media keys. Keep it in step with WebKitAudibleScript in the WebKit adapter.
const char kAudibleScript[] = R"JS((() => {
  const report = __archReportAudible, reportMedia = __archReportMedia, stringify = JSON.stringify, apply = Reflect.apply;
  const session = navigator.mediaSession, handlers = new Map();
  let audible = false, hidden = false, current = null, reported = "null";
  const sounds = (m) => !m.paused && !m.ended && !m.muted && m.volume > 0;
  const largest = (artwork) => {
    let best = "", area = -1;
    for (const image of artwork || []) {
      const sizes = String(image.sizes || "").toLowerCase().split(/\s+/);
      const size = sizes.includes("any") ? Infinity : Math.max(0, ...sizes.map((s) => { const [w, h] = s.split("x").map(Number); return w * h || 0; }));
      if (size > area) { area = size; best = image.src; }
    }
    return best;
  };
  const describe = () => {
    if (hidden || !current || !current.isConnected) return null;
    const metadata = session && session.metadata, duration = current.duration;
    return {
      playing: !current.paused && !current.ended, duration: Number.isFinite(duration) ? duration : 0, live: duration === Infinity,
      position: current.currentTime, rate: current.playbackRate,
      metadata: metadata && { title: metadata.title, artist: metadata.artist, album: metadata.album, artwork: largest(metadata.artwork) },
      next: handlers.has("nexttrack"), previous: handlers.has("previoustrack"),
    };
  };
  const updateMedia = () => { const text = stringify(describe()); if (text !== reported) { reported = text; reportMedia(text); } };
  const update = (event) => {
    if (event && event.target instanceof HTMLMediaElement && sounds(event.target)) current = event.target;
    const media = [...document.querySelectorAll("video, audio")];
    // When the element described last stops sounding while another still sounds, the media keys and Now Playing follow the one still sounding.
    if (!current || !current.isConnected || !sounds(current)) current = media.find(sounds) || current;
    const now = !hidden && media.some(sounds);
    if (now !== audible) { audible = now; report(now); }
    updateMedia();
  };
  for (const type of ["play", "playing", "pause", "ended", "volumechange", "emptied", "seeked", "ratechange", "durationchange", "loadedmetadata"]) document.addEventListener(type, update, true);
  addEventListener("pagehide", () => { hidden = true; update(); });
  addEventListener("pageshow", () => { hidden = false; update(); });
  if (session) {
    const prototype = Object.getPrototypeOf(session), original = prototype.setActionHandler, metadata = Object.getOwnPropertyDescriptor(prototype, "metadata");
    prototype.setActionHandler = function setActionHandler(action, handler) {
      apply(original, this, [action, handler]);
      if (this !== session) return;
      if (typeof handler === "function") handlers.set(action, handler); else handlers.delete(action);
      updateMedia();
    };
    if (metadata && metadata.set) Object.defineProperty(prototype, "metadata", { ...metadata, set(value) { apply(metadata.set, this, [value]); if (this === session) updateMedia(); } });
  }
  // The browser runs media actions through this function, which pages can call but not replace: the page's own handler, or else the media itself.
  Object.defineProperty(window, "__archMediaControl", { value: (action) => {
    const handler = handlers.get(action);
    if (handler) return void apply(handler, session, [{ action }]);
    if (action === "play" && current) current.play().catch(() => {});
    if (action === "pause") { if (current) current.pause(); for (const m of document.querySelectorAll("video, audio")) if (sounds(m)) m.pause(); }
  } });
})())JS";

// Records the anchor's default action without replacing navigation or creating a second page.
// The native sender stays in this closure. Script popups clear evidence before calling the original window.open.
const char kLinkActivationScript[] = R"JS((report => {
  const apply = Reflect.apply, nativeOpen = window.open, later = setTimeout;
  const clear = () => report("");
  for (const type of ["click", "auxclick"]) {
    addEventListener(type, clear, true);
    addEventListener(type, event => {
      if (!event.isTrusted || event.defaultPrevented || (event.button !== 0 && event.button !== 1)) return;
      const link = event.composedPath().find(node => node instanceof HTMLAnchorElement || node instanceof HTMLAreaElement);
      if (!link || link.hasAttribute("download") || [...link.relList].some(token => token.toLowerCase() === "opener")) return;
      const target = (link.target || document.querySelector("base[target]")?.target || "").toLowerCase();
      if (target && !["_self", "_top", "_parent", "_blank"].includes(target)) return;
      if (!/^https?:$/.test(link.protocol)) return;
      report(link.href);
      later(clear, 0);
    });
  }
  window.open = function open() {
    clear();
    return apply(nativeOpen, this, arguments);
  };
}))JS";

class LinkActivationReporter : public CefV8Handler {
public:
    bool Execute(const CefString &name, CefRefPtr<CefV8Value> object, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &retval,
                 CefString &exception) override {
        CefRefPtr<CefV8Context> context = CefV8Context::GetCurrentContext();
        CefRefPtr<CefFrame> frame = context ? context->GetFrame() : nullptr;
        if (frame && arguments.size() == 1 && arguments[0]->IsString()) {
            CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(kLinkActivation);
            message->GetArgumentList()->SetString(0, arguments[0]->GetStringValue());
            frame->SendProcessMessage(PID_BROWSER, message);
        }
        return true;
    }
private:
    IMPLEMENT_REFCOUNTING(LinkActivationReporter);
};

// Sends a frame's audible state from its renderer to the browser, which tracks each frame.
class AudibleReporter : public CefV8Handler {
public:
    bool Execute(const CefString &name, CefRefPtr<CefV8Value> object, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &retval,
                 CefString &exception) override {
        CefRefPtr<CefV8Context> context = CefV8Context::GetCurrentContext();
        CefRefPtr<CefFrame> frame = context ? context->GetFrame() : nullptr;
        if (arguments.size() == 1 && arguments[0]->IsBool() && frame) {
            CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(kAudibleReport);
            message->GetArgumentList()->SetBool(0, arguments[0]->GetBoolValue());
            frame->SendProcessMessage(PID_BROWSER, message);
        }
        return true;
    }

private:
    IMPLEMENT_REFCOUNTING(AudibleReporter);
};

// Sends a frame's media, as the JSON text the media script writes, from its renderer to the browser.
class MediaReporter : public CefV8Handler {
public:
    bool Execute(const CefString &name, CefRefPtr<CefV8Value> object, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &retval,
                 CefString &exception) override {
        CefRefPtr<CefV8Context> context = CefV8Context::GetCurrentContext();
        CefRefPtr<CefFrame> frame = context ? context->GetFrame() : nullptr;
        if (arguments.size() == 1 && arguments[0]->IsString() && frame) {
            CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(kMediaReport);
            message->GetArgumentList()->SetString(0, arguments[0]->GetStringValue());
            frame->SendProcessMessage(PID_BROWSER, message);
        }
        return true;
    }

private:
    IMPLEMENT_REFCOUNTING(MediaReporter);
};

// Evaluates to the function that opens a world's channel in a document. That function takes the native function that sends JSON text to the browser and returns the request's number, and returns the renderer's endpoint: the `channel` the world's scripts receive, `deliver` for posted values, `reply` for replies, and `run` for the world's scripts. Endpoints live in the page's main world, so they keep what they use from the page's reach: the helper evaluates this script in each new document before the page's scripts run, so every endpoint, even one opened after the page has run, calls the built-ins as they were then, and endpoints keep their state in objects without prototypes. Keep the channel in step with `WebKitPageScripts.channelSource` in the WebKit adapter.
const char kPageScriptEndpointOpener[] = R"JS((() => {
  const stringify = JSON.stringify, parse = JSON.parse, apply = Reflect.apply, create = Object.create, freeze = Object.freeze, report = reportError;
  const PromiseType = Promise, TypeErrorType = TypeError;
  const listen = EventTarget.prototype.addEventListener, readyState = Object.getOwnPropertyDescriptor(Document.prototype, "readyState").get;
  const call = (target, args) => { try { apply(target, undefined, args); } catch (error) { report(error); } };
  return (post) => {
    const listeners = create(null), replies = create(null);
    let listenerCount = 0;
    const channel = freeze({
      send: (value) => new PromiseType((resolve) => {
        const json = stringify(value);
        if (typeof json !== "string") throw new TypeErrorType("A page script can send only values JSON can hold.");
        replies[post(json)] = resolve;
      }),
      onMessage: (listener) => {
        if (typeof listener !== "function") throw new TypeErrorType("A page script's message listener must be a function.");
        listeners[listenerCount++] = listener;
      },
    });
    return freeze({
      channel,
      deliver: (json) => { const value = parse(json); for (let i = 0; i < listenerCount; i++) call(listeners[i], [value]); },
      reply: (request, json) => {
        const resolve = replies[request];
        if (!resolve) return;
        delete replies[request];
        resolve(typeof json === "string" ? parse(json) : undefined);
      },
      run: (script, atDocumentEnd) => {
        const start = () => call(script, [channel]);
        if (atDocumentEnd && apply(readyState, document, []) === "loading") apply(listen, document, ["DOMContentLoaded", start, { once: true }]);
        else start();
      },
    });
  };
})())JS";

// One page script as a renderer keeps it.
struct PageScript {
    std::string world;
    std::string source;
    bool atDocumentEnd;
    bool mainFrameOnly;

    bool operator==(const PageScript &) const = default;
};

std::vector<PageScript> ReadPageScripts(CefRefPtr<CefListValue> list) {
    std::vector<PageScript> scripts;
    for (size_t index = 0; list && index < list->GetSize(); index++) {
        CefRefPtr<CefDictionaryValue> entry = list->GetDictionary(index);
        scripts.push_back({entry->GetString(kPageScriptWorldKey).ToString(), entry->GetString(kPageScriptSourceKey).ToString(),
                           entry->GetBool(kPageScriptAtDocumentEndKey), entry->GetBool(kPageScriptMainFrameOnlyKey)});
    }
    return scripts;
}

#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
// The sources of the user style sheets, in order.
std::vector<std::string> ReadUserStyleSheets(CefRefPtr<CefListValue> list) {
    std::vector<std::string> sheets;
    for (size_t index = 0; list && index < list->GetSize(); index++) {
        sheets.push_back(list->GetString(index).ToString());
    }
    return sheets;
}
#endif

// The number of the last value a page script sent from this renderer process. Numbers are never reused, so a reply that comes after its document went away cannot settle a promise of the frame's next document.
int gLastPageScriptRequest = 0;

// Sends the JSON text a page script passes to its world's channel from the renderer to the browser, and returns the request's number, which the reply carries back.
class PageScriptSender : public CefV8Handler {
public:
    explicit PageScriptSender(const std::string &world) : world_(world) {}

    bool Execute(const CefString &name, CefRefPtr<CefV8Value> object, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &retval,
                 CefString &exception) override {
        CefRefPtr<CefV8Context> context = CefV8Context::GetCurrentContext();
        CefRefPtr<CefFrame> frame = context ? context->GetFrame() : nullptr;
        if (arguments.size() != 1 || !arguments[0]->IsString() || !frame) {
            exception = "The page script channel sends only JSON text.";
            return true;
        }
        int request = ++gLastPageScriptRequest;
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(kPageScriptSend);
        message->GetArgumentList()->SetString(0, world_);
        message->GetArgumentList()->SetInt(1, request);
        message->GetArgumentList()->SetString(2, arguments[0]->GetStringValue());
        frame->SendProcessMessage(PID_BROWSER, message);
        retval = CefV8Value::CreateInt(request);
        return true;
    }

private:
    std::string world_;
    IMPLEMENT_REFCOUNTING(PageScriptSender);
};

// Evaluates `code` in the context the caller entered. Returns its value, or nullptr when it throws.
CefRefPtr<CefV8Value> Evaluate(CefRefPtr<CefV8Context> context, const CefString &code) {
    CefRefPtr<CefV8Value> value;
    CefRefPtr<CefV8Exception> exception;
    return context->Eval(code, CefString(), 0, value, exception) ? value : nullptr;
}

// Evaluates a function expression in the context the caller entered. Returns the function, or nullptr when the text is not one.
CefRefPtr<CefV8Value> EvaluateFunction(CefRefPtr<CefV8Context> context, const std::string &function) {
    // On lines of their own, the brackets make any function expression evaluate to its function, and a final line comment in it cannot hide them.
    CefRefPtr<CefV8Value> value = Evaluate(context, "(\n" + function + "\n)");
    return value && value->IsFunction() ? value : nullptr;
}

// Evaluates `script` in the frame's page world. Returns the string it evaluates to, or nothing when the frame has no script context or the script throws or returns another type.
std::optional<CefString> EvaluateString(CefRefPtr<CefFrame> frame, const CefString &script) {
    CefRefPtr<CefV8Context> context = frame->GetV8Context();
    if (!context || !context->Enter()) {
        return std::nullopt;
    }
    std::optional<CefString> result;
    if (CefRefPtr<CefV8Value> value = Evaluate(context, script); value && value->IsString()) {
        result = value->GetStringValue();
    }
    context->Exit();
    return result;
}

// Whether the engine makes named isolated worlds (`CefFrame::GetV8ContextForWorld`, Arch's engine change for VI.6). The bridge builds against engines with it and without it, so the check is on the type, at compile time.
template <typename Frame>
constexpr bool kHasIsolatedWorlds = requires(Frame &frame) { frame.GetV8ContextForWorld(CefString()); };

// The context in which the frame's current document runs the scripts of `world`: the world's own isolated world where the engine makes them, otherwise the page's main world.
template <typename Frame>
CefRefPtr<CefV8Context> WorldContext(Frame *frame, const std::string &world) {
    if constexpr (kHasIsolatedWorlds<Frame>) {
        return frame->GetV8ContextForWorld(world);
    } else {
        return frame->GetV8Context();
    }
}

// Whether `context` is the page's main world context of the frame's document.
bool IsMainWorld(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) {
    CefRefPtr<CefV8Context> main = frame->GetV8Context();
    return main && main->IsSame(context);
}

// Calls the function a world's endpoint holds under `name`, in the context the caller entered.
void CallEndpoint(CefRefPtr<CefV8Value> endpoint, const char *name, const CefV8ValueList &arguments) {
    CefRefPtr<CefV8Value> function = endpoint->GetValue(name);
    if (function && function->IsFunction()) {
        function->ExecuteFunction(nullptr, arguments);
    }
}

// Runs in the helper's renderer processes. It answers the browser's requests for values only a page's script can read, and runs each browser's page scripts with their worlds' channels.
class HelperApp : public CefApp, public CefRenderProcessHandler {
public:
    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

    // A browser's extra info holds its page scripts as they were when the browser was created. CEF can create another object for the same browser in a process that already has one, as when a reload or a same-site navigation commits in a new frame; that object takes the scripts of the one it replaces, which updates have kept current.
    void OnBrowserCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extra_info) override {
        auto current = std::find_if(pageScripts_.begin(), pageScripts_.end(), [&](const BrowserScripts &entry) { return entry.browser->GetIdentifier() == browser->GetIdentifier(); });
        if (current != pageScripts_.end()) {
            pageScripts_.push_back({browser, current->scripts, current->fromCreation});
        } else if (extra_info && extra_info->HasKey(kPageScriptsKey)) {
            pageScripts_.push_back({browser, ReadPageScripts(extra_info->GetList(kPageScriptsKey)), true});
        }
#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
        auto sheets = std::find_if(userStyleSheets_.begin(), userStyleSheets_.end(), [&](const BrowserSheets &entry) { return entry.browser->GetIdentifier() == browser->GetIdentifier(); });
        if (sheets != userStyleSheets_.end()) {
            userStyleSheets_.push_back({browser, sheets->sheets});
        } else if (extra_info && extra_info->HasKey(kUserStyleSheetsKey)) {
            userStyleSheets_.push_back({browser, ReadUserStyleSheets(extra_info->GetList(kUserStyleSheetsKey))});
        }
#endif
    }

    void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override {
        std::erase_if(pageScripts_, [&](const BrowserScripts &entry) { return entry.browser->IsSame(browser); });
#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
        std::erase_if(userStyleSheets_, [&](const BrowserSheets &entry) { return entry.browser->IsSame(browser); });
#endif
    }

    // Every frame's document reports its audible state and its media, through functions pages can call but not replace. Then the browser's user style sheets go in where the engine has them, and the page scripts run, before the page's own scripts: each in its world's isolated world where the engine makes them, otherwise in the main world, which then gets its opener of page script endpoints first.
    // CEF calls this for the context of every world, also the extensions' content script worlds, the worlds DevTools makes, and the page script worlds that the scripts below create, so only the page's main world starts this.
    void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) override {
        if (!IsMainWorld(frame, context) || !context->Enter()) {
            return;
        }
        context->GetGlobal()->SetValue("__archReportAudible", CefV8Value::CreateFunction("__archReportAudible", new AudibleReporter()),
                                       static_cast<cef_v8_propertyattribute_t>(V8_PROPERTY_ATTRIBUTE_READONLY | V8_PROPERTY_ATTRIBUTE_DONTENUM |
                                                                               V8_PROPERTY_ATTRIBUTE_DONTDELETE));
        context->GetGlobal()->SetValue("__archReportMedia", CefV8Value::CreateFunction("__archReportMedia", new MediaReporter()),
                                       static_cast<cef_v8_propertyattribute_t>(V8_PROPERTY_ATTRIBUTE_READONLY | V8_PROPERTY_ATTRIBUTE_DONTENUM |
                                                                               V8_PROPERTY_ATTRIBUTE_DONTDELETE));
        Evaluate(context, kAudibleScript);
        if (CefRefPtr<CefV8Value> install = Evaluate(context, kLinkActivationScript); install && install->IsFunction()) {
            install->ExecuteFunction(nullptr, {CefV8Value::CreateFunction("reportLinkActivation", new LinkActivationReporter())});
        }
        if (!kHasIsolatedWorlds<CefFrame>) {
            AddOpener(context);
        }
        context->Exit();
#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
        // The user style sheets go in before any script of the document runs, so the first paint has them.
        InsertUserStyleSheets(browser, frame, context);
#endif
        RunPageScripts(browser, frame);
    }

    void OnContextReleased(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) override {
        std::erase_if(creationDocuments_, [&](const CreationDocument &document) { return document.context->IsSame(context); });
        std::erase_if(openers_, [&](const EndpointOpener &opener) { return opener.context->IsSame(context); });
        std::erase_if(endpoints_, [&](const WorldEndpoint &endpoint) { return endpoint.context->IsSame(context); });
#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
        std::erase_if(documentSheets_, [&](const DocumentSheets &document) { return document.context->IsSame(context); });
#endif
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefProcessId sourceProcess,
                                  CefRefPtr<CefProcessMessage> message) override {
        CefRefPtr<CefListValue> arguments = message->GetArgumentList();
        if (message->GetName() == kScriptRequest) {
            // A request with a world calls a function with that world's channel; one without evaluates a script, for which a value other than a string counts as a failure.
            std::optional<CefString> result;
            bool succeeded;
            if (arguments->GetType(2) == VTYPE_STRING) {
                succeeded = CallWithChannel(frame, arguments->GetString(2).ToString(), arguments->GetString(1).ToString(), result);
            } else {
                result = EvaluateString(frame, arguments->GetString(1));
                succeeded = result.has_value();
            }
            CefRefPtr<CefProcessMessage> reply = CefProcessMessage::Create(kScriptReply);
            reply->GetArgumentList()->SetInt(0, arguments->GetInt(0));
            reply->GetArgumentList()->SetBool(1, succeeded);
            if (result) {
                reply->GetArgumentList()->SetString(2, *result);
            } else {
                reply->GetArgumentList()->SetNull(2);
            }
            frame->SendProcessMessage(PID_BROWSER, reply);
            return true;
        }
        if (message->GetName() == kPageScriptsUpdate) {
            std::vector<PageScript> scripts = ReadPageScripts(arguments->GetList(0));
            RunMissedPageScripts(frame, scripts);
            SetPageScripts(browser, std::move(scripts));
            return true;
        }
#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
        if (message->GetName() == kUserStyleSheetsUpdate) {
            std::vector<std::string> sheets = ReadUserStyleSheets(arguments->GetList(0));
            bool found = false;
            for (BrowserSheets &entry : userStyleSheets_) {
                if (entry.browser->GetIdentifier() == browser->GetIdentifier()) {
                    entry.sheets = sheets;
                    found = found || entry.browser->IsSame(browser);
                }
            }
            if (!found) {
                userStyleSheets_.push_back({browser, sheets});
            }
            // The frame's current document replaces its sheets now; a document that has not started yet takes them when its context is created.
            if (CefRefPtr<CefV8Context> main = frame ? frame->GetV8Context() : nullptr) {
                auto document = std::find_if(documentSheets_.begin(), documentSheets_.end(), [&](const DocumentSheets &entry) { return entry.context->IsSame(main); });
                if (document != documentSheets_.end()) {
                    InsertUserStyleSheets(browser, frame, main);
                }
            }
            return true;
        }
#endif
        if (message->GetName() == kPageScriptReply) {
            Deliver(frame, arguments->GetString(0).ToString(), "reply", [&] {
                CefRefPtr<CefV8Value> json = arguments->GetType(2) == VTYPE_STRING ? CefV8Value::CreateString(arguments->GetString(2)) : CefV8Value::CreateNull();
                return CefV8ValueList{CefV8Value::CreateInt(arguments->GetInt(1)), json};
            });
            return true;
        }
        if (message->GetName() == kPageScriptDelivery) {
            Deliver(frame, arguments->GetString(0).ToString(), "deliver", [&] { return CefV8ValueList{CefV8Value::CreateString(arguments->GetString(1))}; });
            return true;
        }
        return false;
    }

private:
    // The page scripts of one browser in this process. During a navigation, CEF can create a browser object before it destroys the old one with the same identifier, so the scripts belong to the object. `fromCreation` marks scripts from the browser's extra info that no update has replaced yet.
    struct BrowserScripts {
        CefRefPtr<CefBrowser> browser;
        std::vector<PageScript> scripts;
        bool fromCreation;
    };

    // A document that started with the scripts of its browser's extra info, which can be older than the browser's scripts: the browser sends the current ones to a new frame, but CEF does not deliver them before the frame's first document. Kept until an update comes or the document goes.
    struct CreationDocument {
        CefRefPtr<CefV8Context> context;
        std::vector<PageScript> scripts;
    };

    // The function that opens world endpoints in one document, made before the page's scripts ran.
    struct EndpointOpener {
        CefRefPtr<CefV8Context> context;
        CefRefPtr<CefV8Value> open;
    };

    // A world's endpoint in one document.
    struct WorldEndpoint {
        std::string world;
        CefRefPtr<CefV8Context> context;
        CefRefPtr<CefV8Value> endpoint;
    };

#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
    // The user style sheets of one browser in this process, kept per object as its page scripts are.
    struct BrowserSheets {
        CefRefPtr<CefBrowser> browser;
        std::vector<std::string> sheets;
    };

    // The user style sheets inserted into one document, whose main world context names it: each sheet's source with the key the engine gave it.
    struct DocumentSheets {
        CefRefPtr<CefV8Context> context;
        std::vector<std::pair<std::string, CefString>> inserted;
    };

    // Brings the user style sheets of the frame's document, whose main world context is `main`, to the browser's sheets, in their order. Each insertion and removal restyles the whole document, shadow trees included, so the sheets that already lead in the requested order stay, and only those after the first difference go out and in, which keeps the order.
    void InsertUserStyleSheets(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> main) {
        auto document = std::find_if(documentSheets_.begin(), documentSheets_.end(), [&](const DocumentSheets &entry) { return entry.context->IsSame(main); });
        if (document == documentSheets_.end()) {
            documentSheets_.push_back({main, {}});
            document = documentSheets_.end() - 1;
        }
        auto found = std::find_if(userStyleSheets_.begin(), userStyleSheets_.end(), [&](const BrowserSheets &entry) { return entry.browser->IsSame(browser); });
        if (found == userStyleSheets_.end()) {
            found = std::find_if(userStyleSheets_.begin(), userStyleSheets_.end(), [&](const BrowserSheets &entry) { return entry.browser->GetIdentifier() == browser->GetIdentifier(); });
        }
        const std::vector<std::string> wanted = found != userStyleSheets_.end() ? found->sheets : std::vector<std::string>();
        std::vector<std::pair<std::string, CefString>> &inserted = document->inserted;
        size_t common = 0;
        while (common < inserted.size() && common < wanted.size() && inserted[common].first == wanted[common]) {
            common++;
        }
        for (size_t index = common; index < inserted.size(); index++) {
            frame->RemoveUserStyleSheet(inserted[index].second);
        }
        inserted.resize(common);
        for (size_t index = common; index < wanted.size(); index++) {
            CefString key = frame->InsertUserStyleSheet(wanted[index]);
            if (!key.empty()) {
                inserted.push_back({wanted[index], key});
            }
        }
    }
#endif

    // Sets the scripts of every object of the browser in this process, since an update can reach the object that a new one is replacing.
    void SetPageScripts(CefRefPtr<CefBrowser> browser, std::vector<PageScript> scripts) {
        bool found = false;
        for (BrowserScripts &entry : pageScripts_) {
            if (entry.browser->GetIdentifier() == browser->GetIdentifier()) {
                entry.scripts = scripts;
                entry.fromCreation = false;
                found = found || entry.browser->IsSame(browser);
            }
        }
        if (!found) {
            pageScripts_.push_back({browser, std::move(scripts), false});
        }
    }

    // Runs in the frame's current document the scripts of `scripts` that it missed because it started with its browser's older scripts from the extra info.
    void RunMissedPageScripts(CefRefPtr<CefFrame> frame, const std::vector<PageScript> &scripts) {
        CefRefPtr<CefV8Context> main = frame->GetV8Context();
        auto document = main ? std::find_if(creationDocuments_.begin(), creationDocuments_.end(), [&](const CreationDocument &entry) { return entry.context->IsSame(main); })
                             : creationDocuments_.end();
        if (document == creationDocuments_.end()) {
            return;
        }
        const std::vector<PageScript> ran = std::move(document->scripts);
        creationDocuments_.erase(document);
        for (const PageScript &script : scripts) {
            if (std::find(ran.begin(), ran.end(), script) == ran.end()) {
                RunPageScript(frame, script);
            }
        }
    }

    // Runs the browser's page scripts that apply to the frame in its new document, each in its world's context. A script can run code that creates another frame's context and runs these again, so the loop goes over its own copy.
    void RunPageScripts(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
        auto found = std::find_if(pageScripts_.begin(), pageScripts_.end(), [&](const BrowserScripts &entry) { return entry.browser->IsSame(browser); });
        if (found == pageScripts_.end()) {
            return;
        }
        const std::vector<PageScript> scripts = found->scripts;
        if (found->fromCreation) {
            if (CefRefPtr<CefV8Context> main = frame->GetV8Context()) {
                creationDocuments_.push_back({main, scripts});
            }
        }
        for (const PageScript &script : scripts) {
            RunPageScript(frame, script);
        }
    }

    // Runs one page script in the frame's current document, in its world's context, unless it is for main frames only and the frame is not one.
    void RunPageScript(CefRefPtr<CefFrame> frame, const PageScript &script) {
        if (script.mainFrameOnly && !frame->IsMain()) {
            return;
        }
        CefRefPtr<CefV8Context> context = WorldContext(frame.get(), script.world);
        if (!context || !context->Enter()) {
            return;
        }
        CefRefPtr<CefV8Value> endpoint = OpenEndpoint(context, script.world);
        CefRefPtr<CefV8Value> function = EvaluateFunction(context, script.source);
        if (endpoint && function) {
            CallEndpoint(endpoint, "run", {function, CefV8Value::CreateBool(script.atDocumentEnd)});
        }
        context->Exit();
    }

    // Makes the opener of world endpoints in the document of `context`, which the caller entered. Returns it, or nullptr when the opener script fails.
    CefRefPtr<CefV8Value> AddOpener(CefRefPtr<CefV8Context> context) {
        CefRefPtr<CefV8Value> open = Evaluate(context, kPageScriptEndpointOpener);
        if (!open || !open->IsFunction()) {
            return nullptr;
        }
        openers_.push_back({context, open});
        return open;
    }

    // The world's endpoint in the document of `context`, or nullptr when the document has none.
    CefRefPtr<CefV8Value> FindEndpoint(CefRefPtr<CefV8Context> context, const std::string &world) {
        for (const WorldEndpoint &endpoint : endpoints_) {
            if (endpoint.world == world && endpoint.context->IsSame(context)) {
                return endpoint.endpoint;
            }
        }
        return nullptr;
    }

    // The world's endpoint in the document of `context`, which the caller entered, opened there with the document's opener if the document has none. An isolated world's context gets its opener with its first endpoint, since the page cannot change that world's built-ins; the main world has one only from before the page's scripts ran. nullptr when the document has no opener or the opener fails.
    CefRefPtr<CefV8Value> OpenEndpoint(CefRefPtr<CefV8Context> context, const std::string &world) {
        if (CefRefPtr<CefV8Value> endpoint = FindEndpoint(context, world)) {
            return endpoint;
        }
        auto opener = std::find_if(openers_.begin(), openers_.end(), [&](const EndpointOpener &entry) { return entry.context->IsSame(context); });
        CefRefPtr<CefV8Value> open = opener != openers_.end() ? opener->open : kHasIsolatedWorlds<CefFrame> ? AddOpener(context) : nullptr;
        if (!open) {
            return nullptr;
        }
        CefRefPtr<CefV8Value> endpoint = open->ExecuteFunction(nullptr, {CefV8Value::CreateFunction("send", new PageScriptSender(world))});
        if (!endpoint || !endpoint->IsObject()) {
            return nullptr;
        }
        endpoints_.push_back({world, context, endpoint});
        return endpoint;
    }

    // Calls `function`, a function expression, with the world's channel in the frame's current document. Returns whether it ran without throwing, with the string it returned in `result`.
    bool CallWithChannel(CefRefPtr<CefFrame> frame, const std::string &world, const std::string &function, std::optional<CefString> &result) {
        CefRefPtr<CefV8Context> context = WorldContext(frame.get(), world);
        if (!context || !context->Enter()) {
            return false;
        }
        CefRefPtr<CefV8Value> endpoint = OpenEndpoint(context, world);
        CefRefPtr<CefV8Value> callee = EvaluateFunction(context, function);
        CefRefPtr<CefV8Value> value = endpoint && callee ? callee->ExecuteFunction(nullptr, {endpoint->GetValue("channel")}) : nullptr;
        if (value && value->IsString()) {
            result = value->GetStringValue();
        }
        context->Exit();
        return value != nullptr;
    }

    // Calls a function of the world's endpoint in the frame's current document with the arguments `makeArguments` creates there. Nothing happens when the document has no endpoint for the world.
    template <typename MakeArguments>
    void Deliver(CefRefPtr<CefFrame> frame, const std::string &world, const char *name, MakeArguments makeArguments) {
        CefRefPtr<CefV8Context> context = WorldContext(frame.get(), world);
        if (!context || !context->Enter()) {
            return;
        }
        if (CefRefPtr<CefV8Value> endpoint = FindEndpoint(context, world)) {
            CallEndpoint(endpoint, name, makeArguments());
        }
        context->Exit();
    }

    std::vector<BrowserScripts> pageScripts_;
    std::vector<CreationDocument> creationDocuments_;
    // The endpoint openers and endpoints of the documents in this process, removed as their contexts go.
    std::vector<EndpointOpener> openers_;
    std::vector<WorldEndpoint> endpoints_;
#if defined(ARCH_CEF_USER_STYLE_SHEET_API)
    std::vector<BrowserSheets> userStyleSheets_;
    std::vector<DocumentSheets> documentSheets_;
#endif
    IMPLEMENT_REFCOUNTING(HelperApp);
};

}  // namespace

CefRefPtr<CefApp> cef_bridge::MakeHelperApp() {
    return new HelperApp();
}
