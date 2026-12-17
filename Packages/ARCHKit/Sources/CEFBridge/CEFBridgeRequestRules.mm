// The request rules that the browser process applies to a browser's requests (`-[ARCHCEFBrowser setRequestRules:]`): it blocks, redirects, changes, answers, and records them before they leave, so the rules reach every document from its start, every kind of request, and the requests of the browser's workers without a tab, such as its service workers.
#import "CEFBridgeInternal.h"

#include <dispatch/dispatch.h>

#include <algorithm>
#include <atomic>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "include/cef_request.h"
#include "include/cef_resource_handler.h"
#include "include/cef_response.h"
#include "include/cef_response_filter.h"

using namespace cef_bridge;

@interface ARCHCEFRequestRule ()
@property (nonatomic, readonly) NSRegularExpression *pattern;
@end

namespace {

// How long one rule may take to match one address on the IO thread before it counts as runaway and stops matching.
constexpr NSTimeInterval kRuleMatchTimeLimit = 0.05;

// A pattern made only of literal text and `.*`, optionally anchored with `^` and `$`, as the agents' address patterns become (`BrowserAgentHost.urlFilter`): matched by finding its literal parts in order, in time linear in the address, instead of by the regular expression engine, which backtracks once for every `.*` and every position.
struct Glob {
    std::vector<NSString *> parts;
    bool anchorsStart = false;
    bool anchorsEnd = false;
};

std::optional<Glob> ParseGlob(NSString *pattern) {
    static NSCharacterSet *special = [NSCharacterSet characterSetWithCharactersInString:@"\\^$.+?()[]{}|*"];
    Glob glob;
    NSUInteger length = pattern.length, start = 0, end = length;
    if (length > 0 && [pattern characterAtIndex:0] == '^') {
        glob.anchorsStart = true;
        start = 1;
    }
    // A final `$` anchors unless a backslash escapes it, which an odd count of backslashes before it does.
    if (end > start && [pattern characterAtIndex:end - 1] == '$') {
        NSUInteger slashes = 0;
        while (end - 1 - slashes > start && [pattern characterAtIndex:end - 2 - slashes] == '\\') {
            slashes++;
        }
        if (slashes % 2 == 0) {
            glob.anchorsEnd = true;
            end--;
        }
    }
    NSMutableString *part = [NSMutableString string];
    for (NSUInteger index = start; index < end; index++) {
        unichar character = [pattern characterAtIndex:index];
        if (character == '\\') {
            if (index + 1 >= end) {
                return std::nullopt;
            }
            unichar escaped = [pattern characterAtIndex:++index];
            // Only an escaped special character is plain text; `\d` and the like are classes.
            if (![special characterIsMember:escaped]) {
                return std::nullopt;
            }
            [part appendFormat:@"%C", escaped];
        } else if (character == '.' && index + 1 < end && [pattern characterAtIndex:index + 1] == '*') {
            glob.parts.push_back([part copy]);
            part = [NSMutableString string];
            index++;
        } else if ([special characterIsMember:character] || character == '\n' || character == '\r') {
            return std::nullopt;
        } else {
            [part appendFormat:@"%C", character];
        }
    }
    glob.parts.push_back([part copy]);
    return glob;
}

// Whether `url` matches, as the case-insensitive regular expression would: each part after the previous one, the first at the start and the last at the end where anchored. The caller leaves addresses with a line break, which `.` does not match, to the regular expression.
bool MatchesGlob(const Glob &glob, NSString *url) {
    const NSStringCompareOptions options = NSCaseInsensitiveSearch;
    NSUInteger position = 0, length = url.length;
    for (size_t index = 0; index < glob.parts.size(); index++) {
        NSString *part = glob.parts[index];
        const bool first = index == 0, last = index + 1 == glob.parts.size();
        if (last && glob.anchorsEnd) {
            if (part.length > length - position) {
                return false;
            }
            NSRange tail = NSMakeRange(length - part.length, part.length);
            if (first && glob.anchorsStart && tail.location != 0) {
                return false;
            }
            return part.length == 0 || [url compare:part options:options range:tail] == NSOrderedSame;
        }
        if (part.length == 0) {
            continue;
        }
        NSRange found = first && glob.anchorsStart
            ? ([url rangeOfString:part options:options | NSAnchoredSearch range:NSMakeRange(0, length)])
            : [url rangeOfString:part options:options range:NSMakeRange(position, length - position)];
        if (found.location == NSNotFound) {
            return false;
        }
        position = NSMaxRange(found);
    }
    return true;
}

}  // namespace

@implementation ARCHCEFRequestRule {
    NSRegularExpression *_pattern;
    std::optional<Glob> _glob;
    // Set once the regular expression ran past its time limit; the rule then matches nothing.
    std::atomic<bool> _runaway;
}

- (instancetype)initWithIdentifier:(NSString *)identifier
                           pattern:(NSRegularExpression *)pattern
                              site:(NSString *)site
                           methods:(NSArray<NSString *> *)methods
                            action:(ARCHCEFRequestAction)action {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _pattern = pattern;
        _glob = ParseGlob(pattern.pattern);
        _runaway = false;
        _site = site.lowercaseString;
        NSMutableArray<NSString *> *upper = [NSMutableArray arrayWithCapacity:methods.count];
        for (NSString *method in methods) {
            [upper addObject:method.uppercaseString];
        }
        _methods = [upper copy];
        _action = action;
        _headers = @{};
        _removedHeaders = @[];
        _mockStatus = 200;
    }
    return self;
}

- (BOOL)matchesURL:(NSString *)url method:(NSString *)method documentHost:(NSString *)documentHost {
    if (_methods.count > 0 && ![_methods containsObject:method.uppercaseString]) {
        return NO;
    }
    if (_site) {
        NSString *host = documentHost.lowercaseString;
        if (!host || !([host isEqualToString:_site] || [host hasSuffix:[@"." stringByAppendingString:_site]])) {
            return NO;
        }
    }
    if (_glob && [url rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound) {
        return MatchesGlob(*_glob, url);
    }
    if (_runaway) {
        return NO;
    }
    // Another pattern can backtrack for longer than any request may wait, which on the IO thread would hold up every request of the app, so a match that runs past the time limit stops, counts as none, and turns the rule off.
    __block BOOL matched = NO, timedOut = NO;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:kRuleMatchTimeLimit];
    [_pattern enumerateMatchesInString:url options:NSMatchingReportProgress range:NSMakeRange(0, url.length)
                            usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
        if (result) {
            matched = YES;
            *stop = YES;
        } else if (deadline.timeIntervalSinceNow < 0) {
            timedOut = YES;
            *stop = YES;
        }
    }];
    if (timedOut && !matched) {
        _runaway = true;
        NSLog(@"Arch request rule %@ took longer than %.0f ms to match and no longer applies.", _identifier, kRuleMatchTimeLimit * 1000);
    }
    return matched;
}

@end

@interface ARCHCEFRequestRecord ()
@property (nonatomic, readwrite, copy) NSString *url;
@property (nonatomic, readwrite, copy) NSString *method;
@property (nonatomic, readwrite, copy) NSString *resourceType;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *rules;
@property (nonatomic, readwrite) NSDate *date;
@property (nonatomic, readwrite) BOOL blocked;
@property (nonatomic, readwrite) BOOL mocked;
@property (nonatomic, readwrite) BOOL fromWorker;
@property (nonatomic, readwrite, copy, nullable) NSString *redirectedTo;
@property (nonatomic, readwrite) NSInteger status;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, NSString *> *requestHeaders;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, NSString *> *responseHeaders;
@property (nonatomic, readwrite, copy, nullable) NSString *requestBody;
@property (nonatomic, readwrite, copy, nullable) NSString *responseBody;
@property (nonatomic, readwrite, copy, nullable) NSString *error;
@end

@implementation ARCHCEFRequestRecord
@end

namespace {

// The longest body a record keeps, as the page hook keeps.
constexpr NSUInteger kBodyLimit = 8192;

NSString *Clip(NSString *text) {
    return text.length > kBodyLimit ? [[text substringToIndex:kBodyLimit] stringByAppendingString:@"…"] : text;
}

// The text of a body's first bytes: UTF-8 without a character the cut split at the end, or Latin-1 when the bytes are not UTF-8.
NSString *DecodeText(const char *bytes, size_t length) {
    size_t end = length;
    // Steps back over the last character when its sequence runs past the end.
    for (size_t back = 1; back <= 3 && back <= length; ++back) {
        const unsigned char byte = static_cast<unsigned char>(bytes[length - back]);
        if ((byte & 0xC0) == 0x80) {
            continue;
        }
        const size_t needed = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1;
        if (needed > back) {
            end = length - back;
        }
        break;
    }
    NSData *data = [NSData dataWithBytes:bytes length:end];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:[NSData dataWithBytes:bytes length:length] encoding:NSISOLatin1StringEncoding];
}

NSString *ResourceTypeName(cef_resource_type_t type) {
    switch (type) {
        case RT_MAIN_FRAME:
        case RT_NAVIGATION_PRELOAD_MAIN_FRAME:
            return @"document";
        case RT_SUB_FRAME:
        case RT_NAVIGATION_PRELOAD_SUB_FRAME:
            return @"subdocument";
        case RT_STYLESHEET:
            return @"stylesheet";
        case RT_SCRIPT:
            return @"script";
        case RT_IMAGE:
        case RT_FAVICON:
            return @"image";
        case RT_FONT_RESOURCE:
            return @"font";
        case RT_MEDIA:
            return @"media";
        case RT_XHR:
            return @"xhr";
        case RT_PING:
            return @"ping";
        case RT_WORKER:
        case RT_SHARED_WORKER:
        case RT_SERVICE_WORKER:
            return @"worker";
        default:
            return @"other";
    }
}

NSDictionary<NSString *, NSString *> *Dictionary(const CefRequest::HeaderMap &map) {
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (const auto &[name, value] : map) {
        NSString *key = ToNSString(name);
        headers[key] = headers[key] ? [NSString stringWithFormat:@"%@, %@", headers[key], ToNSString(value)] : ToNSString(value);
    }
    return headers;
}

// The text of a request's body, or nil when it has none; a file part shows as its name.
NSString *BodyText(CefRefPtr<CefPostData> data) {
    if (!data) {
        return nil;
    }
    CefPostData::ElementVector elements;
    data->GetElements(elements);
    // Copies at most what a record keeps, so that a large upload is not copied whole on the IO thread.
    constexpr size_t kKept = kBodyLimit * 4;
    std::string bytes;
    for (const CefRefPtr<CefPostDataElement> &element : elements) {
        if (bytes.size() >= kKept) {
            break;
        }
        if (element->GetType() == PDE_TYPE_BYTES) {
            // `GetBytes` reads up to the size it is given from the element's start, so only the part a record keeps is copied.
            std::vector<char> buffer(std::min(element->GetBytesCount(), kKept - bytes.size()));
            const size_t count = element->GetBytes(buffer.size(), buffer.data());
            bytes.append(buffer.data(), std::min(count, buffer.size()));
        } else if (element->GetType() == PDE_TYPE_FILE) {
            NSString *file = [NSString stringWithFormat:@"[file %@]", ToNSString(element->GetFile())];
            bytes.append(file.UTF8String, std::min(strlen(file.UTF8String), kKept - bytes.size()));
        }
    }
    return DecodeText(bytes.data(), bytes.size()) ?: [NSString stringWithFormat:@"[%lu bytes]", (unsigned long)bytes.size()];
}

// What the rules that match one request do to it, combined as the page hook combines them.
struct Plan {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    bool block = false;
    ARCHCEFRequestRule *mock = nil;
    NSString *redirect = nil;
    NSMutableDictionary<NSString *, NSString *> *set = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *remove = [NSMutableArray array];
    NSString *body = nil;
    bool bodies = false;
};

Plan MakePlan(NSArray<ARCHCEFRequestRule *> *rules, NSString *url, NSString *method, NSString *documentHost) {
    Plan plan;
    for (ARCHCEFRequestRule *rule in rules) {
        if (![rule matchesURL:url method:method documentHost:documentHost]) {
            continue;
        }
        [plan.ids addObject:rule.identifier];
        switch (rule.action) {
            case ARCHCEFRequestActionBlock:
                plan.block = true;
                break;
            case ARCHCEFRequestActionMock:
                if (!plan.mock) {
                    plan.mock = rule;
                }
                break;
            case ARCHCEFRequestActionRedirect:
                if (!plan.redirect && rule.redirectURL) {
                    plan.redirect = [NSURL URLWithString:rule.redirectURL relativeToURL:[NSURL URLWithString:url]].absoluteString ?: rule.redirectURL;
                }
                break;
            case ARCHCEFRequestActionModify:
                [plan.set addEntriesFromDictionary:rule.headers];
                [plan.remove addObjectsFromArray:rule.removedHeaders];
                if (rule.body) {
                    plan.body = rule.body;
                }
                break;
            case ARCHCEFRequestActionObserve:
                plan.bodies = plan.bodies || rule.recordsBodies;
                break;
        }
    }
    return plan;
}

// Every open browser's holder, with rules or without, for the requests of workers without a tab.
std::mutex gHoldersMutex;
std::vector<CefRefPtr<RequestRuleHolder>> gHolders;

// What tells two rule lists apart: each rule's name, pattern, action, site, and methods.
NSString *RulesSignature(NSArray<ARCHCEFRequestRule *> *rules) {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:rules.count];
    for (ARCHCEFRequestRule *rule in rules) {
        [parts addObject:[NSString stringWithFormat:@"%@\x1f%@\x1f%ld\x1f%@\x1f%@\x1f%@\x1f%ld\x1f%@\x1f%@\x1f%@\x1f%d", rule.identifier, rule.pattern.pattern, (long)rule.action,
                                                     rule.site ?: @"", [rule.methods componentsJoinedByString:@","], rule.redirectURL ?: @"", (long)rule.mockStatus,
                                                     rule.headers ?: @{}, rule.removedHeaders ?: @[], rule.body ?: @"", rule.recordsBodies]];
    }
    return [parts componentsJoinedByString:@"\x1e"];
}

class Holder : public RequestRuleHolder {
public:
    explicit Holder(void (^deliver)(ARCHCEFRequestRecord *)) : deliver_(deliver) {}

    void SetRules(NSArray<ARCHCEFRequestRule *> *rules) override {
        std::lock_guard<std::mutex> lock(mutex_);
        rules_ = [rules copy];
    }

    NSArray<ARCHCEFRequestRule *> *Rules() override {
        std::lock_guard<std::mutex> lock(mutex_);
        return rules_;
    }

    // CEF calls it on the UI thread (`OnAfterCreated`), so the context's storage is read there and the IO thread compares only text.
    void SetRequestContext(CefRefPtr<CefRequestContext> context) override {
        NSString *key = RequestRulesStorageKey(context, MemoryStorageKey());
        std::lock_guard<std::mutex> lock(mutex_);
        storageKey_ = key;
    }

    void SetMemoryStorageKey(NSString *key) override {
        std::lock_guard<std::mutex> lock(mutex_);
        memoryKey_ = [key copy];
    }

    NSString *MemoryStorageKey() override {
        std::lock_guard<std::mutex> lock(mutex_);
        return memoryKey_;
    }

    void SetDocumentURL(NSString *url) override {
        std::lock_guard<std::mutex> lock(mutex_);
        documentURL_ = [url copy];
    }

    void Close() override {
        closed_ = true;
        SetRules(@[]);
        {
            std::lock_guard<std::mutex> lock(mutex_);
            storageKey_ = nil;
        }
        std::lock_guard<std::mutex> lock(gHoldersMutex);
        std::erase_if(gHolders, [&](const CefRefPtr<RequestRuleHolder> &holder) { return holder.get() == this; });
    }

    // Whether a worker's request from `origin` through a context with `storageKey` may belong to this browser: its storage is the worker's, and its main frame's document has the worker's origin.
    bool CoversWorker(NSString *storageKey, NSString *origin) {
        NSString *own;
        NSString *document;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            own = storageKey_;
            document = documentURL_;
        }
        if (!own || !storageKey || ![own isEqualToString:storageKey] || !document) {
            return false;
        }
        return [OriginOf(document) isEqualToString:origin];
    }

    void Deliver(ARCHCEFRequestRecord *record) {
        if (closed_) {
            return;
        }
        void (^deliver)(ARCHCEFRequestRecord *) = deliver_;
        dispatch_async(dispatch_get_main_queue(), ^{ deliver(record); });
    }

    // The scheme, host, and port of an address, in lower case, as an origin's text gives them.
    static NSString *OriginOf(NSString *address) {
        NSURL *url = [NSURL URLWithString:address];
        if (!url.scheme || !url.host) {
            return nil;
        }
        NSString *scheme = url.scheme.lowercaseString;
        NSString *origin = [NSString stringWithFormat:@"%@://%@", scheme, url.host.lowercaseString];
        // An origin's text leaves out its scheme's default port.
        const NSInteger port = url.port.integerValue;
        const bool defaultPort = ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"ws"]) ? port == 80 : ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"wss"]) ? port == 443 : false;
        return url.port && !defaultPort ? [origin stringByAppendingFormat:@":%@", url.port] : origin;
    }

private:
    std::mutex mutex_;
    NSArray<ARCHCEFRequestRule *> *rules_ = @[];
    NSString *storageKey_ = nil;
    NSString *memoryKey_ = nil;
    NSString *documentURL_ = nil;
    void (^deliver_)(ARCHCEFRequestRecord *);
    std::atomic<bool> closed_{false};
    IMPLEMENT_REFCOUNTING(Holder);
};

// Answers a request with a rule's status, headers, and body, sending nothing. A cross-origin request gets its origin in `Access-Control-Allow-Origin` unless the rule sets that header, so the page can read the answer, as it reads the page hook's.
class MockHandler : public CefResourceHandler {
public:
    MockHandler(ARCHCEFRequestRule *rule, NSString *origin) : rule_(rule), origin_(origin) {
        const NSInteger status = rule.mockStatus;
        const bool noBody = status == 101 || status == 204 || status == 205 || status == 304;
        body_ = noBody ? [NSData data] : ([rule.body dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data]);
    }

    bool Open(CefRefPtr<CefRequest> request, bool &handle_request, CefRefPtr<CefCallback> callback) override {
        handle_request = true;
        return true;
    }

    void GetResponseHeaders(CefRefPtr<CefResponse> response, int64_t &response_length, CefString &redirectUrl) override {
        @autoreleasepool {
            Headers(response, response_length);
        }
    }

    void Headers(CefRefPtr<CefResponse> response, int64_t &response_length) {
        response->SetStatus(static_cast<int>(rule_.mockStatus));
        CefResponse::HeaderMap headers;
        NSString *mime = @"text/plain";
        NSString *charset = @"utf-8";
        bool allowsOrigin = false;
        for (NSString *name in rule_.headers) {
            NSString *value = rule_.headers[name];
            headers.insert({CefString(name.UTF8String), CefString(value.UTF8String)});
            if ([name caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame) {
                NSArray<NSString *> *parts = [value componentsSeparatedByString:@";"];
                mime = [parts.firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                for (NSString *part in parts) {
                    NSString *parameter = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                    if ([parameter.lowercaseString hasPrefix:@"charset="]) {
                        charset = [[parameter substringFromIndex:8] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"' "]];
                    }
                }
            }
            allowsOrigin = allowsOrigin || [name caseInsensitiveCompare:@"Access-Control-Allow-Origin"] == NSOrderedSame;
        }
        if (!allowsOrigin && origin_.length > 0) {
            headers.insert({"Access-Control-Allow-Origin", CefString(origin_.UTF8String)});
            headers.insert({"Access-Control-Allow-Credentials", "true"});
        }
        response->SetMimeType(CefString(mime.UTF8String));
        // The body is the rule's text in UTF-8 unless the rule's `Content-Type` names another charset.
        response->SetCharset(CefString(charset.UTF8String));
        response->SetHeaderMap(headers);
        response_length = static_cast<int64_t>(body_.length);
    }

    bool Read(void *data_out, int bytes_to_read, int &bytes_read, CefRefPtr<CefResourceReadCallback> callback) override {
        const NSUInteger left = body_.length - offset_;
        if (left == 0) {
            bytes_read = 0;
            return false;
        }
        const NSUInteger count = std::min<NSUInteger>(left, static_cast<NSUInteger>(bytes_to_read));
        [body_ getBytes:data_out range:NSMakeRange(offset_, count)];
        offset_ += count;
        bytes_read = static_cast<int>(count);
        return true;
    }

    void Cancel() override {}

private:
    ARCHCEFRequestRule *rule_;
    NSString *origin_;
    NSData *body_;
    NSUInteger offset_ = 0;
    IMPLEMENT_REFCOUNTING(MockHandler);
};

// Passes a response's body on unchanged and keeps its first bytes for the record.
class BodyCapture : public CefResponseFilter {
public:
    bool InitFilter() override { return true; }

    FilterStatus Filter(void *data_in, size_t data_in_size, size_t &data_in_read, void *data_out, size_t data_out_size, size_t &data_out_written) override {
        const size_t count = std::min(data_in_size, data_out_size);
        if (count > 0) {
            memcpy(data_out, data_in, count);
            std::lock_guard<std::mutex> lock(mutex_);
            if (kept_.size() < kBodyLimit * 4) {
                kept_.append(static_cast<const char *>(data_in), std::min(count, kBodyLimit * 4 - kept_.size()));
            }
        }
        data_in_read = count;
        data_out_written = count;
        return count < data_in_size ? RESPONSE_FILTER_NEED_MORE_DATA : RESPONSE_FILTER_DONE;
    }

    NSString *Text() {
        std::lock_guard<std::mutex> lock(mutex_);
        NSString *text = DecodeText(kept_.data(), kept_.size());
        return text ? Clip(text) : nil;
    }

private:
    std::mutex mutex_;
    std::string kept_;
    IMPLEMENT_REFCOUNTING(BodyCapture);
};

// Applies the rules to one request and its redirects, and records it for the browsers it belongs to once it has finished. CEF calls it on the IO thread.
class RuleRequestHandler : public CefResourceRequestHandler {
public:
    RuleRequestHandler(NSArray<ARCHCEFRequestRule *> *rules, std::vector<CefRefPtr<Holder>> targets, NSString *documentHost, bool fromWorker)
        : rules_(rules), targets_(std::move(targets)), documentHost_(documentHost), fromWorker_(fromWorker) {}

    // CEF calls these on the IO thread, whose loop may drain no autorelease pool, so each drains its own.
    ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request, CefRefPtr<CefCallback> callback) override {
        @autoreleasepool {
            return BeforeResourceLoad(frame, request);
        }
    }

    ReturnValue BeforeResourceLoad(CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request) {
        // CEF calls it again for each redirect. The hop to the address a redirect rule set keeps what the rules did; a server's redirect takes the rules again for its new address.
        NSString *url = ToNSString(request->GetURL());
        if (record_.redirectedTo && [url isEqualToString:record_.redirectedTo]) {
            return RV_CONTINUE;
        }
        NSString *method = ToNSString(request->GetMethod());
        const cef_resource_type_t type = request->GetResourceType();
        // A main frame navigation's document is the one it goes to.
        NSString *host = (type == RT_MAIN_FRAME || type == RT_NAVIGATION_PRELOAD_MAIN_FRAME) ? [NSURL URLWithString:url].host : documentHost_;
        Plan plan = MakePlan(rules_, url, method, host);
        if (plan.ids.count == 0) {
            return RV_CONTINUE;
        }
        if (!record_) {
            record_ = [[ARCHCEFRequestRecord alloc] init];
            // A long address, such as a `data:` one, is cut as a body is.
            record_.url = Clip(url);
            record_.method = method;
            record_.resourceType = ResourceTypeName(type);
            record_.rules = @[];
            record_.date = [NSDate date];
            record_.fromWorker = fromWorker_;
            record_.requestHeaders = @{};
            record_.responseHeaders = @{};
        }
        NSMutableArray<NSString *> *ids = [record_.rules mutableCopy];
        for (NSString *identifier in plan.ids) {
            if (![ids containsObject:identifier]) {
                [ids addObject:identifier];
            }
        }
        record_.rules = ids;
        bodies_ = bodies_ || plan.bodies;
        if (plan.block) {
            record_.blocked = YES;
            CefRequest::HeaderMap headers;
            request->GetHeaderMap(headers);
            record_.requestHeaders = Dictionary(headers);
            Deliver();
            return RV_CANCEL;
        }
        if (plan.mock) {
            mock_ = plan.mock;
            record_.mocked = YES;
            record_.status = plan.mock.mockStatus;
        }
        CefRequest::HeaderMap headers;
        request->GetHeaderMap(headers);
        if (plan.set.count > 0 || plan.remove.count > 0) {
            NSMutableArray<NSString *> *removed = [plan.remove mutableCopy];
            [removed addObjectsFromArray:plan.set.allKeys];
            std::erase_if(headers, [&](const auto &entry) {
                NSString *name = ToNSString(entry.first);
                return [removed indexOfObjectPassingTest:^BOOL(NSString *other, NSUInteger, BOOL *) { return [other caseInsensitiveCompare:name] == NSOrderedSame; }] != NSNotFound;
            });
            for (NSString *name in plan.set) {
                headers.insert({CefString(name.UTF8String), CefString(plan.set[name].UTF8String)});
            }
            request->SetHeaderMap(headers);
        }
        const bool hasBody = ![method isEqualToString:@"GET"] && ![method isEqualToString:@"HEAD"];
        if (plan.body && hasBody) {
            NSData *bytes = [plan.body dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
            CefRefPtr<CefPostData> data = CefPostData::Create();
            CefRefPtr<CefPostDataElement> element = CefPostDataElement::Create();
            element->SetToBytes(bytes.length, bytes.bytes);
            data->AddElement(element);
            request->SetPostData(data);
        }
        record_.requestHeaders = Dictionary(headers);
        if (bodies_ && hasBody) {
            record_.requestBody = Clip(BodyText(request->GetPostData()) ?: @"");
        }
        origin_ = ToNSString(request->GetHeaderByName("Origin"));
        // The network service adds `Origin` after this point for many requests, so a mock also takes the requesting frame's origin when it differs from the request's.
        if (origin_.length == 0 && frame) {
            NSString *frameOrigin = Holder::OriginOf(ToNSString(frame->GetURL()));
            if (frameOrigin && ![frameOrigin isEqualToString:Holder::OriginOf(url)]) {
                origin_ = frameOrigin;
            }
        }
        // A request takes one redirect rule, so that a rule whose target it matches again sends it on only once.
        if (plan.redirect && !mock_ && !record_.redirectedTo && ![plan.redirect isEqualToString:url]) {
            record_.redirectedTo = plan.redirect;
            // CEF treats a changed address as a redirect.
            request->SetURL(CefString(plan.redirect.UTF8String));
        }
        return RV_CONTINUE;
    }

    CefRefPtr<CefResourceHandler> GetResourceHandler(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request) override {
        @autoreleasepool {
            return mock_ ? new MockHandler(mock_, origin_) : nullptr;
        }
    }

    CefRefPtr<CefResponseFilter> GetResourceResponseFilter(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                                                           CefRefPtr<CefResponse> response) override {
        if (!record_ || !bodies_ || mock_) {
            return nullptr;
        }
        capture_ = new BodyCapture();
        return capture_;
    }

    void OnResourceLoadComplete(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request, CefRefPtr<CefResponse> response,
                                URLRequestStatus status, int64_t received_content_length) override {
        @autoreleasepool {
            Complete(response, status);
        }
    }

    void Complete(CefRefPtr<CefResponse> response, URLRequestStatus status) {
        if (!record_ || record_.blocked || delivered_) {
            return;
        }
        if (response) {
            if (!record_.mocked) {
                record_.status = response->GetStatus();
            }
            CefResponse::HeaderMap headers;
            response->GetHeaderMap(headers);
            record_.responseHeaders = Dictionary(headers);
        }
        if (status != UR_SUCCESS) {
            record_.error = status == UR_CANCELED ? @"canceled" : [NSString stringWithFormat:@"failed (%d)", static_cast<int>(response ? response->GetError() : 0)];
        }
        if (bodies_) {
            record_.responseBody = mock_ ? Clip(mock_.body ?: @"") : (capture_ ? capture_->Text() : nil);
        }
        Deliver();
    }

private:
    void Deliver() {
        delivered_ = true;
        for (const CefRefPtr<Holder> &target : targets_) {
            target->Deliver(record_);
        }
    }

    NSArray<ARCHCEFRequestRule *> *rules_;
    std::vector<CefRefPtr<Holder>> targets_;
    NSString *documentHost_;
    bool fromWorker_;
    bool bodies_ = false;
    bool delivered_ = false;
    ARCHCEFRequestRecord *record_ = nil;
    ARCHCEFRequestRule *mock_ = nil;
    NSString *origin_ = nil;
    CefRefPtr<BodyCapture> capture_;
    IMPLEMENT_REFCOUNTING(RuleRequestHandler);
};

}  // namespace

namespace cef_bridge {

CefRefPtr<RequestRuleHolder> RequestRuleHolder::Create(void (^deliver)(ARCHCEFRequestRecord *record)) {
    CefRefPtr<RequestRuleHolder> holder = new Holder(deliver);
    std::lock_guard<std::mutex> lock(gHoldersMutex);
    gHolders.push_back(holder);
    return holder;
}

CefRefPtr<CefResourceRequestHandler> RequestRulesHandlerForBrowser(CefRefPtr<RequestRuleHolder> holder, CefRefPtr<CefBrowser> browser, CefRefPtr<CefRequest> request) {
    // CEF calls it on the IO thread, whose loop may drain no autorelease pool, so the objects made here go at once.
    @autoreleasepool {
    NSArray<ARCHCEFRequestRule *> *rules = holder ? holder->Rules() : nil;
    if (rules.count == 0) {
        return nullptr;
    }
    // A subresource's document is the main frame's, which the browser reads at once on any thread.
    NSString *host = nil;
    if (browser) {
        if (CefRefPtr<CefFrame> main = browser->GetMainFrame()) {
            host = [NSURL URLWithString:ToNSString(main->GetURL())].host;
        }
    }
    return new RuleRequestHandler(rules, {static_cast<Holder *>(holder.get())}, host, false);
    }
}

NSString *RequestRulesStorageKey(CefRefPtr<CefRequestContext> context, NSString *memoryKey) {
    if (!context) {
        return nil;
    }
    // Contexts that share storage share its cache path. A context that keeps its storage in memory has none, so the key of its `ARCHCEFRequestContext`, which its handler and its browsers share, stands for it; two such contexts never share a key.
    NSString *path = ToNSString(context->GetCachePath());
    return path.length > 0 ? path : memoryKey;
}

CefRefPtr<CefResourceRequestHandler> RequestRulesHandlerForWorker(NSString *storageKey, const CefString &initiator) {
    @autoreleasepool {
    NSString *origin = Holder::OriginOf(ToNSString(initiator));
    if (!origin) {
        return nullptr;
    }
    // A worker belongs to no tab, so its requests follow the rules only when every open browser with its storage and origin has the same rules, as the tabs of one agent session's range have; a tab without them, such as the user's own tab outside the range, or another session's, leaves the worker alone.
    std::vector<CefRefPtr<Holder>> targets;
    NSArray<ARCHCEFRequestRule *> *rules = nil;
    NSString *signature = nil;
    {
        std::lock_guard<std::mutex> lock(gHoldersMutex);
        for (const CefRefPtr<RequestRuleHolder> &entry : gHolders) {
            Holder *holder = static_cast<Holder *>(entry.get());
            if (!holder->CoversWorker(storageKey, origin)) {
                continue;
            }
            NSArray<ARCHCEFRequestRule *> *own = holder->Rules();
            NSString *ownSignature = RulesSignature(own);
            if (own.count == 0 || (signature && ![signature isEqualToString:ownSignature])) {
                return nullptr;
            }
            rules = own;
            signature = ownSignature;
            targets.push_back(holder);
        }
    }
    if (targets.empty()) {
        return nullptr;
    }
    return new RuleRequestHandler(rules, std::move(targets), [NSURL URLWithString:origin].host, true);
    }
}

}  // namespace cef_bridge
