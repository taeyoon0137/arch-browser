// Network hosts that an installed script plugin may name in its manifest, and the fetcher of `arch.net.fetch`, which connects to the address it checked.
import Foundation
import Darwin
import Network
import Security

/// An exact DNS host or IP address, or a wildcard for a host's subdomains.
public struct PluginNetworkHost: Hashable, Codable, Sendable, CustomStringConvertible {
    public let description: String
    private let name: String
    private let includesSubdomains: Bool

    /// Validates host syntax and normalizes equivalent IP addresses. The user's host grant decides whether a local or public destination is reachable.
    public init?(_ entry: String) {
        let value = entry.lowercased()
        let wildcard = value.hasPrefix("*.")
        guard let host = Self.normalized(wildcard ? String(value.dropFirst(2)) : value) else { return nil }
        self.name = host
        includesSubdomains = wildcard
        description = wildcard ? "*." + host : host
    }

    private static func normalized(_ value: String) -> String? {
        var host = value.lowercased()
        let bracketed = host.hasPrefix("[") && host.hasSuffix("]")
        if bracketed { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if !bracketed, inet_aton(host, &ipv4) == 1 {
            guard inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            return String(cString: buffer)
        }
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            guard inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            return String(cString: buffer)
        }
        guard !bracketed else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
                  guard let first = label.first, let last = label.last,
                        first.isASCII && first.isLetter || first.isASCII && first.isNumber,
                        last.isASCII && last.isLetter || last.isASCII && last.isNumber,
                        label.count <= 63 else { return false }
                  return label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }), host.utf8.count <= 253 else { return nil }
        return host
    }

    public func covers(_ host: String) -> Bool {
        guard let host = Self.normalized(host) else { return false }
        return includesSubdomains ? host.hasSuffix("." + name) : host == name
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let host = Self(value) else { throw PluginError.hostRefused }
        self = host
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Settings ▸ Extensions' Redirects to Follow: how many redirects a plugin's network request follows, 20 by default, and 0 for no limit.
public enum PluginRedirectSetting {
    public static let key = "plugins.redirectsToFollow"
    public static let defaultValue = 20

    /// The setting's value as a limit: nil for 0, which sets none, and the default while the user has not changed it.
    static var limit: Int? {
        let value = UserDefaults.standard.object(forKey: key) as? Int ?? defaultValue
        return value > 0 ? value : nil
    }
}

/// An HTTP or HTTPS request to a granted host, following the user's redirect setting. Each hop resolves once and connects to one returned address; HTTPS verifies the host's certificate. The connection uses no ambient cookies, credentials, proxy, or cache. Only the request's finite timeout ends it automatically.
final class PluginNetworkFetch: @unchecked Sendable {
    /// Headers owned by this HTTP/1.1 transport's authority, framing, and response decoding.
    static let refusedHeaders: Set<String> = [
        "host", "content-length", "transfer-encoding", "connection", "keep-alive", "upgrade", "accept-encoding",
    ]

    private let hosts: [PluginNetworkHost]
    private let lock = NSLock()
    private var isCancelled = false
    private var exchange: Exchange?
    private var resolution: CheckedContinuation<[NWEndpoint.Host], any Error>?
    /// The most redirects the request follows, or nil for no limit.
    let redirectLimit: Int?

    init(hosts: [PluginNetworkHost]) {
        self.hosts = hosts
        self.redirectLimit = PluginRedirectSetting.limit
    }

    func run(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Self.validate(request)
        let deadline = Self.deadline(of: request)
        return try await withTaskCancellationHandler {
            var request = request
            var hops = 0
            while true {
                guard let url = request.url, let host = Self.checkedHost(of: url, hosts: hosts) else { throw PluginError.hostRefused }
                let addresses = try await resolve(host, deadline: deadline)
                let secure = url.scheme?.lowercased() == "https"
                let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? (secure ? 443 : 80)))!
                let response = try await send(Self.message(for: request), to: host, at: addresses, port: port, secure: secure, expectsBody: request.httpMethod != "HEAD", deadline: deadline)
                guard let next = try Self.redirect(of: request, by: response, hosts: hosts) else {
                    guard let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headerFields) else {
                        throw PluginError.invalidResponse
                    }
                    return (response.body, http)
                }
                hops += 1
                if let redirectLimit, hops > redirectLimit { throw PluginError.redirectRefused }
                request = next
            }
        } onCancel: {
            let exchange = lock.withLock {
                isCancelled = true
                return self.exchange
            }
            finishResolution(.failure(PluginError.stopped))
            exchange?.fail(PluginError.stopped)
        }
    }

    /// When the whole request ends: its `timeoutInterval` from now when that is finite and above 0, and otherwise never.
    static func deadline(of request: URLRequest) -> Date? {
        let now: Date = Date()
        return request.timeoutInterval.isFinite && request.timeoutInterval > 0 ? now.addingTimeInterval(request.timeoutInterval) : nil
    }

    /// Sends the message to the first of the addresses that connects.
    private func send(_ message: Data, to host: String, at addresses: [NWEndpoint.Host], port: NWEndpoint.Port, secure: Bool, expectsBody: Bool, deadline: Date?) async throws -> PluginHTTPResponse {
        var failure: any Error = PluginError.networkUnavailable
        for address in addresses {
            let exchange = Exchange(host: host, address: address, port: port, secure: secure, expectsBody: expectsBody, message: message, deadline: deadline)
            // Registering under the lock, after the cancellation flag's check, means a cancellation either finds this exchange or happened before it, so no exchange starts once the request is cancelled.
            let isCancelled = lock.withLock {
                if !self.isCancelled { self.exchange = exchange }
                return self.isCancelled
            }
            guard !isCancelled else { throw PluginError.stopped }
            do {
                return try await exchange.run()
            } catch Exchange.Failure.notConnected {
                failure = PluginError.networkUnavailable
            }
        }
        throw failure
    }

    /// Refuses a request that the bridge's checks would refuse, for Swift callers that build their own.
    static func validate(_ request: URLRequest) throws {
        let method = request.httpMethod ?? "GET"
        let headers = request.allHTTPHeaderFields ?? [:]
        guard isHTTPToken(method), request.httpBodyStream == nil,
              headers.allSatisfy({ isAllowedHeader(name: $0.key, value: $0.value) }) else { throw PluginError.invalidRequest }
    }

    /// An RFC 9110 token as the name, outside `refusedHeaders`, with a value without control characters other than tab.
    static func isAllowedHeader(name: String, value: String) -> Bool {
        isHTTPToken(name) && !refusedHeaders.contains(name.lowercased())
            && value.unicodeScalars.allSatisfy { $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7f) }
    }

    /// The syntax shared by an HTTP method and header name.
    static func isHTTPToken(_ text: String) -> Bool {
        let symbols = Set("!#$%&'*+-.^_`|~".unicodeScalars)
        return !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            (0x30...0x39).contains(scalar.value) || (0x41...0x5a).contains(scalar.value) || (0x61...0x7a).contains(scalar.value) || symbols.contains(scalar)
        }
    }

    /// getaddrinfo can outlive the fetch. Only the first result, cancellation or deadline resumes the caller.
    private func resolve(_ host: String, deadline: Date?) async throws -> [NWEndpoint.Host] {
        try await withCheckedThrowingContinuation { continuation in
            let cancelled = lock.withLock {
                if !isCancelled { resolution = continuation }
                return isCancelled
            }
            guard !cancelled else { return continuation.resume(throwing: PluginError.stopped) }
            let queue = DispatchQueue.global(qos: .userInitiated)
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { return finishResolution(.failure(PluginError.timedOut)) }
                queue.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    self?.finishResolution(.failure(PluginError.timedOut))
                }
            }
            queue.async { [weak self] in
                let result = Result { try Self.addresses(of: host) }
                self?.finishResolution(result)
            }
        }
    }

    private func finishResolution(_ result: Result<[NWEndpoint.Host], any Error>) {
        let continuation = lock.withLock {
            defer { resolution = nil }
            return resolution
        }
        continuation?.resume(with: result)
    }

    /// The normalized HTTP(S) host covered by the grant, with a valid TCP port when one is given.
    static func checkedHost(of url: URL, hosts: [PluginNetworkHost]) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.port.map({ (1...65_535).contains($0) }) ?? true,
              let rawHost = url.host, let host = PluginNetworkHost(rawHost)?.description, hosts.contains(where: { $0.covers(host) }) else { return nil }
        return host
    }

    /// Resolves once with `getaddrinfo`. Address categories add no restriction to the user's host grant.
    private static func addresses(of host: String) throws -> [NWEndpoint.Host] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &first) == 0, let first else { throw PluginError.hostRefused }
        defer { freeaddrinfo(first) }
        var found: [NWEndpoint.Host] = []
        var item: UnsafeMutablePointer<addrinfo>? = first
        while let address = item {
            defer { item = address.pointee.ai_next }
            guard let raw = address.pointee.ai_addr else { throw PluginError.hostRefused }
            let bytes: [UInt8]
            switch address.pointee.ai_family {
            case AF_INET:
                bytes = withUnsafeBytes(of: raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }) { Array($0) }
            case AF_INET6:
                bytes = withUnsafeBytes(of: raw.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }) { Array($0) }
            default: throw PluginError.hostRefused
            }
            // A mapped address connects as its IPv4 address.
            let isMapped = bytes.count == 16 && bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff
            if bytes.count == 4 || isMapped, let ipv4 = IPv4Address(Data(bytes.suffix(4))) { found.append(.ipv4(ipv4)) }
            else if let ipv6 = IPv6Address(Data(bytes)) { found.append(.ipv6(ipv6)) }
            else { throw PluginError.hostRefused }
        }
        guard !found.isEmpty else { throw PluginError.hostRefused }
        return found
    }

    /// The HTTP/1.1 request: the method, the path and query, `Host`, the plugin's headers, `Accept` and `User-Agent` unless it set them, `Accept-Encoding: identity`, `Connection: close`, and `Content-Length` with the body.
    static func message(for request: URLRequest) throws -> Data {
        guard let url = request.url, let host = url.host?.lowercased(),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw PluginError.invalidRequest }
        let method = request.httpMethod ?? "GET"
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { target += "?" + query }
        guard !target.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value >= 0x7f }) else { throw PluginError.invalidRequest }
        let headers = request.allHTTPHeaderFields ?? [:]
        let given = Set(headers.keys.map { $0.lowercased() })
        let authorityHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let authority = authorityHost + (url.port.map { ":\($0)" } ?? "")
        var lines = ["\(method) \(target) HTTP/1.1", "Host: \(authority)"]
        lines += headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        if !given.contains("authorization"), let user = components.user {
            let credentials = Data((user + ":" + (components.password ?? "")).utf8).base64EncodedString()
            lines.append("Authorization: Basic \(credentials)")
        }
        if !given.contains("accept") { lines.append("Accept: */*") }
        if !given.contains("user-agent") { lines.append("User-Agent: Arch") }
        lines += ["Accept-Encoding: identity", "Connection: close"]
        let body = request.httpBody ?? Data()
        if !body.isEmpty || ["POST", "PUT", "PATCH"].contains(method) { lines.append("Content-Length: \(body.count)") }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    /// The next redirect within the host grant. HEAD stays HEAD on 303. Other 303 responses and 301 or 302 after POST continue with GET and no body. Another origin drops credentials.
    static func redirect(of request: URLRequest, by response: PluginHTTPResponse, hosts: [PluginNetworkHost]) throws -> URLRequest? {
        guard [301, 302, 303, 307, 308].contains(response.status), let location = response.header("location") else { return nil }
        guard let current = request.url, let url = URL(string: location, relativeTo: current)?.absoluteURL,
              let host = checkedHost(of: url, hosts: hosts) else { throw PluginError.redirectRefused }
        var next = request
        next.url = url
        if (response.status == 303 && request.httpMethod != "HEAD") || (response.status == 301 || response.status == 302) && request.httpMethod == "POST" {
            next.httpMethod = "GET"
            next.httpBody = nil
            next.setValue(nil, forHTTPHeaderField: "Content-Type")
        }
        if host != current.host.flatMap({ PluginNetworkHost($0)?.description }) || url.scheme?.lowercased() != current.scheme?.lowercased() || url.port != current.port {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            next.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        return next
    }

    /// One connection to one checked address, on its own queue, which every state change runs on.
    private final class Exchange: @unchecked Sendable {
        /// The exchange's own failure, which lets the fetcher try the next checked address.
        enum Failure: Error {
            /// The connection ended before it was ready, so another address may still connect.
            case notConnected
        }

        private let queue = DispatchQueue(label: "xyz.taeyoon.arch.plugin-fetch")
        private let connection: NWConnection
        private let message: Data
        private let deadline: Date?
        private let expectsBody: Bool
        private var buffer = Data()
        private var chunkHead: PluginHTTPResponse?
        private var chunkOffset = 0
        private var decoded = Data()
        private var isReady = false
        private var continuation: CheckedContinuation<PluginHTTPResponse, any Error>?
        private var pendingFailure: (any Error)?

        init(host: String, address: NWEndpoint.Host, port: NWEndpoint.Port, secure: Bool, expectsBody: Bool, message: Data, deadline: Date?) {
            self.message = message
            self.deadline = deadline
            self.expectsBody = expectsBody
            let tls = NWProtocolTLS.Options()
            let security = tls.securityProtocolOptions
            sec_protocol_options_set_tls_server_name(security, host)
            sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
            sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
            // The connection's endpoint is an address, so the certificate is checked against the host's name, as a connection by name would check it.
            sec_protocol_options_set_verify_block(security, { _, trust, complete in
                let trust = sec_trust_copy_ref(trust).takeRetainedValue()
                SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
                complete(SecTrustEvaluateWithError(trust, nil))
            }, queue)
            let tcp = NWProtocolTCP.Options()
            if let deadline {
                let seconds = max(1, deadline.timeIntervalSinceNow.rounded(.up))
                tcp.connectionTimeout = seconds >= Double(Int.max) ? Int.max : Int(seconds)
            }
            let parameters = NWParameters(tls: secure ? tls : nil, tcp: tcp)
            parameters.preferNoProxies = true
            connection = NWConnection(host: address, port: port, using: parameters)
        }

        func run() async throws -> PluginHTTPResponse {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if let pendingFailure { return continuation.resume(throwing: pendingFailure) }
                    self.continuation = continuation
                    if let deadline {
                        let remaining = deadline.timeIntervalSinceNow
                        guard remaining > 0 else { return finish(.failure(PluginError.timedOut)) }
                        queue.asyncAfter(deadline: .now() + remaining) { [weak self] in self?.finish(.failure(PluginError.timedOut)) }
                    }
                    connection.stateUpdateHandler = { [weak self] state in self?.change(to: state) }
                    connection.start(queue: queue)
                }
            }
        }

        /// Ends the exchange with the error from any thread; an exchange that has not started ends at its start.
        func fail(_ error: any Error) {
            queue.async { [self] in
                if continuation == nil { pendingFailure = error } else { finish(.failure(error)) }
            }
        }

        private func change(to state: NWConnection.State) {
            switch state {
            case .ready:
                isReady = true
                connection.send(content: message, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.finish(.failure(PluginError.networkUnavailable)) }
                })
                receive()
            case .waiting, .failed:
                finish(.failure(isReady ? PluginError.networkUnavailable : Failure.notConnected))
            default:
                break
            }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                guard let self, continuation != nil else { return }
                if let data { buffer.append(data) }
                do {
                    if let response = try PluginHTTPResponse.parse(buffer, ended: isComplete || error != nil, expectsBody: expectsBody,
                                                                   chunkHead: &chunkHead, offset: &chunkOffset, decoded: &decoded) { return finish(.success(response)) }
                } catch {
                    return finish(.failure(error))
                }
                if error != nil { return finish(.failure(PluginError.networkUnavailable)) }
                receive()
            }
        }

        private func finish(_ result: Result<PluginHTTPResponse, any Error>) {
            guard let continuation else { return }
            self.continuation = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(with: result)
        }
    }
}

/// A response read from an HTTP/1.1 connection that the fetcher closes after it: its status, headers, and body, framed by `Transfer-Encoding: chunked`, `Content-Length`, or the end of the connection.
struct PluginHTTPResponse: Equatable {
    let status: Int
    let headers: [(name: String, value: String)]
    let body: Data

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.body == rhs.body && lhs.headers.map(\.name) == rhs.headers.map(\.name) && lhs.headers.map(\.value) == rhs.headers.map(\.value)
    }

    /// The first value of the header, by name in any case.
    func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name }?.value
    }

    /// The headers as `HTTPURLResponse` takes them, repeated names joined with commas.
    var headerFields: [String: String] {
        var fields: [String: String] = [:]
        for (name, value) in headers {
            if let key = fields.keys.first(where: { $0.lowercased() == name.lowercased() }) { fields[key]! += ", " + value } else { fields[name] = value }
        }
        return fields
    }

    /// The response once `data` holds all of it, or nil while more may come. `ended` says the connection has closed, after which a response that is not whole is invalid. Interim 1xx responses are skipped. Throws `PluginError.invalidResponse` for a malformed head, framing, or a compressed body. No size caps the head or the body.
    static func parse(_ data: Data, ended: Bool, expectsBody: Bool, chunkHead: inout PluginHTTPResponse?, offset: inout Int, decoded: inout Data) throws -> PluginHTTPResponse? {
        if let chunkHead {
            return try chunkHead.chunks(of: data, ended: ended, offset: &offset, body: &decoded)
        }
        let separator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: separator) else {
            if ended { throw PluginError.invalidResponse }
            return nil
        }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .isoLatin1) else { throw PluginError.invalidResponse }
        let lines = head.components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard statusLine.count >= 2, statusLine[0] == "HTTP/1.1" || statusLine[0] == "HTTP/1.0", statusLine[1].count == 3,
              let status = Int(statusLine[1]), (100...599).contains(status) else { throw PluginError.invalidResponse }
        var headers: [(name: String, value: String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), let first = line.first, first != " ", first != "\t" else { throw PluginError.invalidResponse }
            let name = String(line[..<colon])
            guard !name.isEmpty, !name.contains(where: { $0 == " " || $0 == "\t" }) else { throw PluginError.invalidResponse }
            headers.append((name, line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))))
        }
        let rest = data[end.upperBound...]
        if (100...199).contains(status) {
            guard status != 101 else { throw PluginError.invalidResponse }
            return try parse(rest, ended: ended, expectsBody: expectsBody, chunkHead: &chunkHead, offset: &offset, decoded: &decoded)
        }
        let response = PluginHTTPResponse(status: status, headers: headers, body: Data())
        if !expectsBody { return response }
        if let encoding = response.header("content-encoding"), encoding.lowercased() != "identity" { throw PluginError.invalidResponse }
        let body: Data?
        if status == 204 || status == 304 {
            body = Data()
        } else if let transfer = response.header("transfer-encoding") {
            guard transfer.lowercased() == "chunked", response.header("content-length") == nil else { throw PluginError.invalidResponse }
            chunkHead = response
            offset = rest.startIndex
            return try response.chunks(of: data, ended: ended, offset: &offset, body: &decoded)
        } else if response.header("content-length") != nil {
            let values = Set(headers.filter { $0.name.lowercased() == "content-length" }.flatMap { $0.value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } })
            guard values.count == 1, let value = values.first, !value.isEmpty, value.allSatisfy(\.isASCII), value.allSatisfy(\.isNumber), let count = Int(value) else {
                throw PluginError.invalidResponse
            }
            if rest.count >= count { body = Data(rest.prefix(count)) }
            else if ended { throw PluginError.invalidResponse }
            else { body = nil }
        } else {
            body = ended ? Data(rest) : nil
        }
        return body.map { PluginHTTPResponse(status: status, headers: headers, body: $0) }
    }

    /// The body of a chunked message once its last chunk and trailers have arrived, or nil before then.
    private func chunks(of data: Data, ended: Bool, offset: inout Int, body: inout Data) throws -> PluginHTTPResponse? {
        let lineEnd = Data("\r\n".utf8)
        var index = offset
        while true {
            guard let sizeEnd = data[index...].range(of: lineEnd) else {
                if ended { throw PluginError.invalidResponse }
                return nil
            }
            guard let line = String(data: data[index..<sizeEnd.lowerBound], encoding: .ascii),
                  let sizeText = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first?.trimmingCharacters(in: .whitespaces),
                  // Hex digits only: `Int(_:radix:)` also reads a sign, and a negative size would make an invalid range.
                  !sizeText.isEmpty, sizeText.allSatisfy(\.isHexDigit), sizeText.allSatisfy(\.isASCII),
                  let size = Int(sizeText, radix: 16) else { throw PluginError.invalidResponse }
            index = sizeEnd.upperBound
            if size == 0 {
                // Trailers follow until an empty line.
                while true {
                    guard let trailerEnd = data[index...].range(of: lineEnd) else {
                        if ended { throw PluginError.invalidResponse }
                        return nil
                    }
                    let isEmpty = trailerEnd.lowerBound == index
                    index = trailerEnd.upperBound
                    if isEmpty { return PluginHTTPResponse(status: status, headers: headers, body: body) }
                }
            }
            guard data.endIndex - index >= 2, size <= data.endIndex - index - 2 else {
                if ended { throw PluginError.invalidResponse }
                return nil
            }
            body.append(data[index..<(index + size)])
            index += size
            guard data[index..<(index + 2)] == lineEnd else { throw PluginError.invalidResponse }
            index += 2
            offset = index
        }
    }
}
