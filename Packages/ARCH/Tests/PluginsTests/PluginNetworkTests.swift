// Plugin network access follows granted HTTP(S) hosts, including local destinations and explicit ports; tests cover host syntax, request framing, redirects, responses, and the current grant at each request.
import Foundation
import Network
import Testing
@testable import Plugins

@Suite struct PluginNetworkHostTests {
    @Test func acceptsLocalAndPublicHostsAndValidatesSyntax() {
        for entry in ["", "-a.example.com", "a_b.example.com", "example..com", "example.com:443", "[not-ipv6]"] {
            #expect(PluginNetworkHost(entry) == nil, "\(entry)")
        }
        for entry in ["api.example.com", "*.example.com", "API.Example.COM", "1password.com", "a1.b2", "localhost", "a.localhost", "printer",
                      "example.com.", "127.0.0.1", "127.1", "0x7f.0x1", "10.0.0.1", "192.168.1.1", "[::1]", "fd12:3456::1"] {
            #expect(PluginNetworkHost(entry) != nil, "\(entry)")
        }
        let wildcard = PluginNetworkHost("*.example.com")!
        #expect(wildcard.covers("api.example.com") && !wildcard.covers("example.com") && !wildcard.covers("badexample.com"))
        #expect(PluginNetworkHost("127.1")?.covers("127.0.0.1") == true)
        #expect(PluginNetworkHost("[::1]")?.covers("0:0:0:0:0:0:0:1") == true)
        #expect(PluginNetworkHost("example.com.")?.covers("example.com") == true)
    }

    @Test func resolvesGrantedLocalAddresses() async throws {
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            let addresses = try await PluginNetworkFetch.resolve(URL(string: "http://\(host):8080/")!, hosts: [PluginNetworkHost(host)!])
            #expect(!addresses.isEmpty)
        }
    }

    @Test func fetchesFromAGrantedLoopbackHTTPPort() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "arch.plugin-network-test")
        let (ports, ready) = AsyncThrowingStream<UInt16, any Error>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let port = listener.port { ready.yield(port.rawValue) }
                ready.finish()
            case .failed(let error): ready.finish(throwing: error)
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let response = Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nlocal".utf8)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        defer {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
        }
        var iterator = ports.makeAsyncIterator()
        let port = try #require(try await iterator.next())
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/status")!)
        request.timeoutInterval = 5
        let (body, response) = try await PluginNetworkFetch(hosts: [PluginNetworkHost("127.0.0.1")!]).run(request)
        #expect(response.statusCode == 200 && body == Data("local".utf8))
    }

    @Test func reachesGrantedHTTPHostsAtTheRequestedPort() {
        let hosts = [PluginNetworkHost("api.example.com")!, PluginNetworkHost("*.example.org")!, PluginNetworkHost("localhost")!, PluginNetworkHost("127.0.0.1")!, PluginNetworkHost("::1")!]
        func host(_ address: String) -> String? { PluginNetworkFetch.checkedHost(of: URL(string: address)!, hosts: hosts) }
        #expect(host("https://api.example.com/v1?q=1") == "api.example.com")
        #expect(host("https://API.example.com:443/") == "api.example.com")
        #expect(host("https://a.example.org/") == "a.example.org")
        #expect(host("http://api.example.com/") == "api.example.com")
        #expect(host("https://api.example.com:8443/") == "api.example.com")
        #expect(host("http://localhost:8080/") == "localhost")
        #expect(host("http://127.0.0.1:8080/") == "127.0.0.1")
        #expect(host("http://[::1]:8080/") == "::1")
        #expect(host("https://user@api.example.com/") == "api.example.com")
        for address in ["https://api.example.com:0/", "https://api.example.com:65536/",
                        "https://example.com/", "https://example.org/", "https://192.168.1.2/", "wss://api.example.com/"] {
            #expect(host(address) == nil, "\(address)")
        }
    }
}

@Suite struct PluginNetworkMessageTests {
    private let hosts = [PluginNetworkHost("api.example.com")!, PluginNetworkHost("cdn.example.com")!]

    private func request(_ address: String = "https://api.example.com/v1/items?q=a%20b#part", method: String = "GET", headers: [String: String] = [:], body: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body.map { Data($0.utf8) }
        return request
    }

    @Test func refusesHeadersAndBodiesItDoesNotSend() {
        for headers in [["Host": "evil.example"], ["Transfer-Encoding": "chunked"], ["Connection": "upgrade"], ["Upgrade": "websocket"],
                        ["Accept-Encoding": "gzip"], ["Bad Name": "x"], ["Naïve": "x"], ["X-Null": "a\u{0}b"]] {
            #expect(throws: PluginError.invalidRequest, "\(headers)") { try PluginNetworkFetch.validate(request(headers: headers)) }
        }
        // URLRequest drops a value with a line break, and the bridge checks the plugin's headers before they reach one.
        #expect(!PluginNetworkFetch.isAllowedHeader(name: "X-Split", value: "a\r\nInjected: b") && !PluginNetworkFetch.isAllowedHeader(name: "X-Split", value: "a\nb"))
        #expect(PluginNetworkFetch.isAllowedHeader(name: "X-Tab", value: "a\tb"))
        #expect(throws: Never.self) { try PluginNetworkFetch.validate(request(body: "a")) }
        for method in ["HEAD", "OPTIONS", "PROPFIND", "CUSTOM"] {
            #expect(throws: Never.self) { try PluginNetworkFetch.validate(request(method: method)) }
        }
        #expect(throws: Never.self) { try PluginNetworkFetch.validate(request("https://u:p@api.example.com/")) }
        #expect(throws: Never.self) { try PluginNetworkFetch.validate(request(headers: ["Cookie": "a=b", "Origin": "https://a", "Referer": "https://a/path", "Proxy-Authorization": "x"])) }
        #expect(throws: PluginError.invalidRequest) { try PluginNetworkFetch.validate(request(method: "BAD METHOD")) }
        #expect(throws: Never.self) { try PluginNetworkFetch.validate(request(method: "POST", headers: ["Content-Type": "application/json", "Authorization": "Bearer t"], body: "{}")) }
        // No size caps a request's headers or body.
        #expect(throws: Never.self) { try PluginNetworkFetch.validate(request(method: "POST", headers: ["X-Big": String(repeating: "a", count: 100_000)], body: String(repeating: "b", count: 2_000_000))) }
    }

    /// No fixed time ends a request: only a finite `timeoutInterval` above 0, which the plugin's own `timeout` option sets, gives it a deadline.
    @Test func endsARequestOnlyAtTheTimeoutItNames() {
        let now = Date()
        var timed = request()
        timed.timeoutInterval = 5
        #expect(PluginNetworkFetch.deadline(of: timed, from: now) == now.addingTimeInterval(5))
        timed.timeoutInterval = .infinity
        #expect(PluginNetworkFetch.deadline(of: timed, from: now) == nil)
    }

    @Test func writesAnHTTP11RequestThatClosesTheConnection() throws {
        let get = String(decoding: try PluginNetworkFetch.message(for: request(headers: ["X-Key": "k"])), as: UTF8.self)
        #expect(get == "GET /v1/items?q=a%20b HTTP/1.1\r\nHost: api.example.com\r\nX-Key: k\r\nAccept: */*\r\nUser-Agent: Arch\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n")
        let post = String(decoding: try PluginNetworkFetch.message(for: request("https://api.example.com", method: "POST", headers: ["Accept": "text/plain"], body: "hé")), as: UTF8.self)
        #expect(post == "POST / HTTP/1.1\r\nHost: api.example.com\r\nAccept: text/plain\r\nUser-Agent: Arch\r\nAccept-Encoding: identity\r\nConnection: close\r\nContent-Length: 3\r\n\r\nhé")
        let local = String(decoding: try PluginNetworkFetch.message(for: request("http://[::1]:8080/status")), as: UTF8.self)
        #expect(local.contains("Host: [::1]:8080\r\n"))
        let ipv6 = String(decoding: try PluginNetworkFetch.message(for: request("https://[2001:db8::1]/")), as: UTF8.self)
        #expect(ipv6.contains("Host: [2001:db8::1]\r\n"))
        let basic = String(decoding: try PluginNetworkFetch.message(for: request("https://u:p@api.example.com/")), as: UTF8.self)
        #expect(basic.contains("Authorization: Basic dTpw\r\n"))
    }

    @Test func followsRedirectsOnlyWithinTheGrant() throws {
        func response(_ status: Int, _ location: String?) -> PluginHTTPResponse {
            PluginHTTPResponse(status: status, headers: location.map { [("Location", $0)] } ?? [], body: Data())
        }
        let post = request(method: "POST", headers: ["Authorization": "Bearer t", "Content-Type": "text/plain"], body: "a")
        let seeOther = try #require(try PluginNetworkFetch.redirect(of: post, by: response(303, "/done"), hosts: hosts))
        #expect(seeOther.url?.absoluteString == "https://api.example.com/done" && seeOther.httpMethod == "GET" && seeOther.httpBody == nil)
        #expect(seeOther.value(forHTTPHeaderField: "Content-Type") == nil && seeOther.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let kept = try #require(try PluginNetworkFetch.redirect(of: post, by: response(307, "https://cdn.example.com/x"), hosts: hosts))
        #expect(kept.httpMethod == "POST" && kept.httpBody == Data("a".utf8) && kept.value(forHTTPHeaderField: "Authorization") == nil)
        let otherPort = try #require(try PluginNetworkFetch.redirect(of: post, by: response(307, "http://api.example.com:8080/x"), hosts: hosts))
        #expect(otherPort.url?.port == 8080 && otherPort.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(try PluginNetworkFetch.redirect(of: post, by: response(200, "/x"), hosts: hosts) == nil)
        #expect(try PluginNetworkFetch.redirect(of: post, by: response(302, nil), hosts: hosts) == nil)
        for location in ["https://evil.example/", "https://127.0.0.1/", "file:///etc/passwd"] {
            #expect(throws: PluginError.redirectRefused, "\(location)") { try PluginNetworkFetch.redirect(of: post, by: response(302, location), hosts: hosts) }
        }
    }

    @Test func readsResponsesByTheirFraming() throws {
        func parse(_ text: String, ended: Bool = false) throws -> PluginHTTPResponse? { try PluginHTTPResponse.parse(Data(text.utf8), ended: ended) }
        let length = try #require(try parse("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"))
        #expect(length.status == 200 && length.body == Data("hello".utf8) && length.header("content-type") == "text/plain")
        #expect(try parse("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel") == nil)
        #expect(throws: PluginError.invalidResponse) { try parse("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", ended: true) }
        let chunked = try #require(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4;x=y\r\nWiki\r\n5\r\npedia\r\n0\r\nX-Trailer: a\r\n\r\n"))
        #expect(chunked.body == Data("Wikipedia".utf8))
        #expect(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nWi") == nil)
        let closed = try #require(try parse("HTTP/1.0 404 Not Found\r\n\r\nmissing", ended: true))
        #expect(closed.status == 404 && closed.body == Data("missing".utf8))
        #expect(try parse("HTTP/1.1 200 OK\r\n\r\npart") == nil)
        let interim = try #require(try parse("HTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"))
        #expect(interim.status == 204 && interim.body.isEmpty)
        let head = try #require(try PluginHTTPResponse.parse(Data("HTTP/1.1 200 OK\r\nContent-Length: 100\r\nContent-Encoding: gzip\r\n\r\n".utf8), ended: true, expectsBody: false))
        #expect(head.status == 200 && head.body.isEmpty)
        #expect(try parse("HTTP/1.1 200 OK\r\nContent-Le") == nil)
        let repeated = try #require(try parse("HTTP/1.1 200 OK\r\nSet-Thing: a\r\nset-thing: b\r\nContent-Length: 0\r\n\r\n"))
        #expect(repeated.headerFields == ["Set-Thing": "a, b", "Content-Length": "0"])
        for malformed in ["HTTP/2 200\r\n\r\n", "HTTP/1.1 2000 OK\r\n\r\n", "HTTP/1.1 200 OK\r\n folded\r\n\r\n", "HTTP/1.1 200 OK\r\nNo-Colon\r\n\r\n",
                          "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 0\r\n\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n",
                          "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 3\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab",
                          "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-1\r\nab\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n+4\r\nWiki\r\n0\r\n\r\n", "HTTP/1.1 101 Switching\r\n\r\n"] {
            #expect(throws: PluginError.invalidResponse, "\(malformed)") { try parse(malformed) }
        }
        // No size caps the head or the body: a large one waits for the rest and then reads whole.
        let large = 6 * 1024 * 1024
        #expect(try parse("HTTP/1.1 200 OK\r\nContent-Length: \(large)\r\n\r\n") == nil)
        #expect(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n\(String(large, radix: 16))\r\n") == nil)
        #expect(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n100000000\r\n") == nil)
        #expect(try parse("HTTP/1.1 200 OK\r\nX: " + String(repeating: "a", count: 100_000)) == nil)
        let whole = try #require(try parse("HTTP/1.1 200 OK\r\nContent-Length: \(large)\r\n\r\n" + String(repeating: "x", count: large)))
        #expect(whole.body.count == large)
    }
}

@MainActor
@Suite struct PluginNetworkGrantTests {
    private let folder = TemporaryFolder()

    private func manager() -> PluginManager {
        PluginManager(persona: UUID(), directory: folder.url, builtIns: [], secretStore: MemorySecretStore())
    }

    /// Installs, enabled, a plugin that asks for `api.example.com` and the background script.
    private func install(in manager: PluginManager, background: String = "") async throws -> InstalledPlugin {
        let root = folder.url.appendingPathComponent("Packages/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"id": "org.example.net", "name": "Net", "version": "1", "apiVersion": 1, "summary": "Fetches.", "permissions": [{"network": ["api.example.com"]}], "background": "b.js", "contributes": {"commands": [{"id": "get", "title": "Get"}]}}"#
        try Data(manifest.utf8).write(to: root.appendingPathComponent("plugin.json"))
        try Data(background.utf8).write(to: root.appendingPathComponent("b.js"))
        let package = try await manager.stage(root)
        try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: true)
        return try #require(manager.plugins.first)
    }

    private static func answer(_ request: URLRequest, _ hosts: [PluginNetworkHost]) -> (Data, HTTPURLResponse) {
        (Data("ok".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!)
    }

    /// No rate caps a plugin's requests: well past the sixty a minute an earlier build allowed, each one still goes out.
    @Test func startsEveryRequestWithoutARateCap() async throws {
        let manager = manager()
        defer { manager.close() }
        let sent = Recorder()
        manager.networkTransport = { request, hosts in
            sent.record(request)
            return Self.answer(request, hosts)
        }
        let context = manager.makeContext(for: try await install(in: manager))
        let request = URLRequest(url: URL(string: "https://api.example.com/a")!)
        for _ in 0..<120 {
            #expect(try await context.fetch(request).0 == Data("ok".utf8))
        }
        #expect(sent.requests.count == 120)
    }

    @Test func checksTheGrantAndTheAddressAtEachRequest() async throws {
        let manager = manager()
        defer { manager.close() }
        manager.networkTransport = { request, hosts in Self.answer(request, hosts) }
        let installed = try await install(in: manager)
        let context = manager.makeContext(for: installed)
        for address in ["https://other.example.com/", "https://localhost/"] {
            await #expect(throws: PluginError.hostRefused, "\(address)") { try await context.fetch(URLRequest(url: URL(string: address)!)) }
        }
        for address in ["http://api.example.com/", "https://api.example.com:8443/"] {
            _ = try await context.fetch(URLRequest(url: URL(string: address)!))
        }
        let request = URLRequest(url: URL(string: "https://api.example.com/a")!)
        _ = try await context.fetch(request)
        // A revoke takes effect on the context that the running instance holds.
        manager.revoke(.network, from: installed.id)
        await #expect(throws: PluginError.permissionDenied(.network)) { try await context.fetch(request) }
        // A switched-off plugin's new context fetches nothing either.
        let fresh = try await install(in: manager)
        manager.setEnabled(false, for: fresh.id)
        await #expect(throws: PluginError.permissionDenied(.network)) { try await manager.makeContext(for: fresh).fetch(request) }
    }

    @Test func endingTheContextStopsItsRequests() async throws {
        let manager = manager()
        defer { manager.close() }
        manager.networkTransport = { request, hosts in
            try await Task.sleep(for: .seconds(30))
            return Self.answer(request, hosts)
        }
        let context = manager.makeContext(for: try await install(in: manager))
        let fetch = Task { try await context.fetch(URLRequest(url: URL(string: "https://api.example.com/a")!)) }
        try await Task.sleep(for: .milliseconds(100))
        context.end()
        await #expect(throws: PluginError.stopped) { try await fetch.value }
    }

    @Test func fetchesThroughTheBridge() async throws {
        let manager = manager()
        defer { manager.close() }
        let recorder = Recorder()
        manager.networkTransport = { request, hosts in
            recorder.record(request)
            return Self.answer(request, hosts)
        }
        let background = """
        arch.commands.onRun("get", async () => {
          const reply = await arch.net.fetch("https://api.example.com/v1", { method: "POST", headers: { "Content-Type": "text/plain" }, body: "hi", timeout: 12 });
          await arch.storage.set("reply", reply);
          try { await arch.net.fetch("https://api.example.com/v1", { headers: { "Transfer-Encoding": "chunked" } }); } catch (error) { await arch.storage.set("refused", error.message); }
        });
        """
        let installed = try await install(in: manager, background: background)
        await manager.run(PluginCommandRef(plugin: installed.id, command: "get"), PluginInvocation(tab: nil))
        let storage = manager.makeContext(for: installed).storage
        #expect(await eventually { storage.value(forKey: "refused") != nil })
        #expect(storage.value(forKey: "reply") == .object(["status": .number(200), "headers": .object(["Content-Type": .string("text/plain")]), "text": .string("ok")]))
        #expect(storage.value(forKey: "refused") == .string("invalidRequest"))
        let sent = recorder.requests.first
        #expect(recorder.requests.count == 1 && sent?.httpMethod == "POST" && sent?.httpBody == Data("hi".utf8) && sent?.value(forHTTPHeaderField: "Content-Type") == "text/plain")
        // The plugin's own timeout sets the request's; none is set without it.
        #expect(sent?.timeoutInterval == 12)
    }
}

/// The requests a test's transport received.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []

    var requests: [URLRequest] { lock.withLock { recorded } }

    func record(_ request: URLRequest) {
        lock.withLock { recorded.append(request) }
    }
}

/// Polls the main actor until the condition holds or sixty seconds pass.
@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    // A generous real-time limit: the loop returns as soon as the condition holds, and a loaded or paused machine still finishes well inside it.
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
