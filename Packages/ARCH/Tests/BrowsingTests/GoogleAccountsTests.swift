// Google accounts: which addresses name an account and how one is rewritten, who started a navigation, the rule that keeps a Persona's account, the store of current indices, and the reading of a `ListAccounts` response shaped as Chromium's `gaia::ParseBinaryListAccountsData` expects. The fixtures hold made-up addresses only.
import ARCHEngine
import ARCHTestSupport
@testable import Browsing
import Foundation
import Testing

@Suite struct GoogleAccountAddressTests {
    private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

    @Test func servicePagesNameTheirAccountInThePathOrInAuthuser() throws {
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://mail.google.com/mail/u/2/#inbox")) == 2)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://mail.google.com/mail/u/0/?ogwsfsd=true#settings")) == 0)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://drive.google.com/drive/u/1/quota")) == 1)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://calendar.google.com/calendar/u/3/r/eventedit")) == 3)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://docs.google.com/document/u/1/")) == 1)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://keep.google.com/u/4/#NEWNOTE")) == 4)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://docs.google.com/document/d/abc/edit?authuser=1")) == 1)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://mail.google.com/mail/u/1")) == 1)
    }

    @Test func anAddressWithoutAnIndexOrOffTheServicesNamesNone() throws {
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://mail.google.com/mail/")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://docs.google.com/document/d/abc/edit")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://docs.google.com/document/d/abc/edit?authuser=someone@example.com")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://accounts.google.com/u/1/")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://www.google.com/search?q=a&authuser=1")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("http://mail.google.com/mail/u/1/")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://example.com/mail/u/1/")) == nil)
    }

    @Test func servicesWithAPathSegmentTakeIt() throws {
        #expect(GoogleAccountAddress.address(try url("https://mail.google.com/mail/#inbox"), index: 2)?.absoluteString == "https://mail.google.com/mail/u/2/#inbox")
        #expect(GoogleAccountAddress.address(try url("https://mail.google.com/mail"), index: 2)?.absoluteString == "https://mail.google.com/mail/u/2/")
        #expect(GoogleAccountAddress.address(try url("https://mail.google.com/mail/u/0/#inbox/abc"), index: 1)?.absoluteString == "https://mail.google.com/mail/u/1/#inbox/abc")
        #expect(GoogleAccountAddress.address(try url("https://drive.google.com/drive/folders/abc"), index: 1)?.absoluteString == "https://drive.google.com/drive/u/1/folders/abc")
        #expect(GoogleAccountAddress.address(try url("https://calendar.google.com/calendar/r"), index: 3)?.absoluteString == "https://calendar.google.com/calendar/u/3/r")
        #expect(GoogleAccountAddress.address(try url("https://docs.google.com/spreadsheets/"), index: 1)?.absoluteString == "https://docs.google.com/spreadsheets/u/1/")
        #expect(GoogleAccountAddress.address(try url("https://keep.google.com/"), index: 1)?.absoluteString == "https://keep.google.com/u/1/")
        // A segment replaces an authuser the address had.
        #expect(GoogleAccountAddress.address(try url("https://mail.google.com/mail/?authuser=0"), index: 1)?.absoluteString == "https://mail.google.com/mail/u/1/")
    }

    @Test func otherServicePagesTakeAuthuser() throws {
        #expect(GoogleAccountAddress.address(try url("https://docs.google.com/document/d/abc/edit"), index: 2)?.absoluteString == "https://docs.google.com/document/d/abc/edit?authuser=2")
        #expect(GoogleAccountAddress.address(try url("https://docs.google.com/document/d/abc/edit?usp=sharing&authuser=0"), index: 2)?.absoluteString
            == "https://docs.google.com/document/d/abc/edit?usp=sharing&authuser=2")
        #expect(GoogleAccountAddress.address(try url("https://drive.google.com/file/d/abc/view"), index: 1)?.absoluteString == "https://drive.google.com/file/d/abc/view?authuser=1")
        #expect(GoogleAccountAddress.address(try url("https://keep.google.com/#NOTE/abc"), index: 1)?.absoluteString == "https://keep.google.com/u/1/#NOTE/abc")
        // A document address that already has a segment keeps its form.
        #expect(GoogleAccountAddress.address(try url("https://docs.google.com/document/u/1/d/abc/edit"), index: 2)?.absoluteString == "https://docs.google.com/document/u/2/d/abc/edit")
    }

    @Test func switchingGoesToTheServicesStartPageForThatAccount() throws {
        #expect(GoogleAccountAddress.address(try url("https://mail.google.com/mail/u/0/#inbox/abc"), index: 1, servicePage: true)?.absoluteString == "https://mail.google.com/mail/u/1/")
        #expect(GoogleAccountAddress.address(try url("https://drive.google.com/drive/u/0/folders/abc?usp=x"), index: 1, servicePage: true)?.absoluteString == "https://drive.google.com/drive/u/1/")
        #expect(GoogleAccountAddress.address(try url("https://docs.google.com/document/d/abc/edit"), index: 1, servicePage: true)?.absoluteString == "https://docs.google.com/document/d/abc/edit?authuser=1")
    }

    @Test func signInPagesAndOtherSitesAreNeverRewritten() throws {
        for text in ["https://accounts.google.com/ServiceLogin?continue=https://mail.google.com/mail/", "https://accounts.google.com/o/oauth2/v2/auth?client_id=x",
                     "https://www.google.com/search?q=a", "https://www.google.co.kr/maps", "https://google.com/", "https://ogs.google.com/widget/app",
                     "https://example.com/mail/", "http://play.google.com/console/"] {
            #expect(GoogleAccountAddress.address(try url(text), index: 1) == nil)
            #expect(GoogleAccountAddress.destination(for: try url(text), currentIndex: 1, source: .outside) == nil)
        }
    }

    @Test func listedServicesTakeTheSegmentWhereTheirRedirectsKeepIt() throws {
        #expect(GoogleAccountAddress.address(try url("https://play.google.com/console/developers/123/app-list"), index: 2)?.absoluteString
            == "https://play.google.com/console/u/2/developers/123/app-list")
        #expect(GoogleAccountAddress.address(try url("https://search.google.com/search-console"), index: 1)?.absoluteString == "https://search.google.com/u/1/search-console")
        #expect(GoogleAccountAddress.address(try url("https://contacts.google.com/"), index: 1)?.absoluteString == "https://contacts.google.com/u/1/")
        #expect(GoogleAccountAddress.address(try url("https://merchants.google.com/mc/overview"), index: 3)?.absoluteString == "https://merchants.google.com/mc/u/3/overview")
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://play.google.com/console/u/1/developers")) == 1)
        // The store under the same host takes authuser.
        #expect(GoogleAccountAddress.address(try url("https://play.google.com/store/apps"), index: 2)?.absoluteString == "https://play.google.com/store/apps?authuser=2")
    }

    @Test func otherGoogleHostsReadEitherFormAndTakeAuthuser() throws {
        #expect(GoogleAccountAddress.isServicePage(try url("https://console.cloud.google.com/home")))
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://analytics.google.com/analytics/web/?authuser=2")) == 2)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://myaccount.google.com/u/1/intro")) == 1)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://photos.google.com/u/3/albums")) == 3)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://photos.google.com/u/3")) == nil)
        #expect(GoogleAccountAddress.explicitIndex(in: try url("https://gemini.google.com/app")) == nil)
        #expect(GoogleAccountAddress.address(try url("https://console.cloud.google.com/home?project=x"), index: 2)?.absoluteString
            == "https://console.cloud.google.com/home?project=x&authuser=2")
        // A segment the page already has keeps its form.
        #expect(GoogleAccountAddress.address(try url("https://photos.google.com/u/0/albums?authuser=0"), index: 2)?.absoluteString == "https://photos.google.com/u/2/albums")
        #expect(GoogleAccountAddress.destination(for: try url("https://console.cloud.google.com/"), currentIndex: 1, source: .google)?.absoluteString
            == "https://console.cloud.google.com/?authuser=1")
    }

    @Test func navigationsFromOutsideKeepTheCurrentAccount() throws {
        let rule = { (text: String, source: GoogleAccountAddress.Source) in
            GoogleAccountAddress.destination(for: try self.url(text), currentIndex: 2, source: source)?.absoluteString
        }
        #expect(try rule("https://mail.google.com/mail/", .outside) == "https://mail.google.com/mail/u/2/")
        #expect(try rule("https://mail.google.com/mail/u/0/", .outside) == "https://mail.google.com/mail/u/2/")
        #expect(try rule("https://docs.google.com/document/d/abc/edit?authuser=0", .outside) == "https://docs.google.com/document/d/abc/edit?authuser=2")
        // Another named account is followed.
        #expect(try rule("https://mail.google.com/mail/u/1/", .outside) == nil)
        #expect(try rule("https://mail.google.com/mail/u/2/", .outside) == nil)
    }

    @Test func googlesOwnPagesPickTheirAccount() throws {
        let rule = { (text: String, source: GoogleAccountAddress.Source) in
            GoogleAccountAddress.destination(for: try self.url(text), currentIndex: 2, source: source)?.absoluteString
        }
        // Google's account switcher going to account 0 is followed; a link that names none still keeps the account.
        #expect(try rule("https://mail.google.com/mail/u/0/", .google) == nil)
        #expect(try rule("https://drive.google.com/drive/", .google) == "https://drive.google.com/drive/u/2/")
        // The sign-in pages pick the account themselves.
        #expect(try rule("https://mail.google.com/mail/", .accounts) == nil)
        #expect(try rule("https://mail.google.com/mail/u/0/", .accounts) == nil)
    }

    @Test func withTheFirstAccountCurrentNothingChanges() throws {
        #expect(GoogleAccountAddress.destination(for: try url("https://mail.google.com/mail/"), currentIndex: 0, source: .outside) == nil)
    }

    @Test func theSourceIsThePageUnlessTheAppLoaded() throws {
        #expect(GoogleAccountAddress.source(page: try url("https://mail.google.com/mail/u/1/"), isAppLoad: false) == .google)
        #expect(GoogleAccountAddress.source(page: try url("https://www.google.co.kr/search?q=a"), isAppLoad: false) == .google)
        #expect(GoogleAccountAddress.source(page: try url("https://accounts.google.com/AccountChooser"), isAppLoad: false) == .accounts)
        #expect(GoogleAccountAddress.source(page: try url("https://mail.google.com/mail/u/1/"), isAppLoad: true) == .outside)
        #expect(GoogleAccountAddress.source(page: try url("https://example.com/"), isAppLoad: false) == .outside)
        #expect(GoogleAccountAddress.source(page: try url("https://google.evil.example/"), isAppLoad: false) == .outside)
        #expect(GoogleAccountAddress.source(page: try url("https://notgoogle.com/"), isAppLoad: false) == .outside)
        #expect(GoogleAccountAddress.source(page: nil, isAppLoad: false) == .outside)
    }
}

@Suite @MainActor struct GoogleAccountsStoreTests {
    private func withStore(_ body: (GoogleAccounts, URL, UserDefaults) throws -> Void) throws {
        let suite = TestDefaults()
        defer { suite.remove() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite.name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(GoogleAccounts(directory: directory, defaults: suite.defaults), directory, suite.defaults)
    }

    @Test func aCommittedServicePageSetsTheCurrentIndexWhichPersists() throws {
        try withStore { accounts, directory, defaults in
            let persona = UUID()
            accounts.didCommit(try #require(URL(string: "https://mail.google.com/mail/u/2/#inbox")), in: persona, engine: .webKit)
            accounts.didCommit(try #require(URL(string: "https://example.com/u/5/")), in: persona, engine: .webKit)
            #expect(accounts.currentIndex(in: persona) == 2)
            #expect(accounts.currentIndex(in: UUID()) == 0)
            #expect(GoogleAccounts(directory: directory, defaults: defaults).currentIndex(in: persona) == 2)
            #expect(accounts.removeData(ofPersona: persona))
            #expect(GoogleAccounts(directory: directory, defaults: defaults).currentIndex(in: persona) == 0)
        }
    }

    @Test func aServicePageReadsTheListEvenWhenItsAddressNamesNoAccount() throws {
        try withStore { accounts, _, _ in
            let persona = UUID()
            var reads = 0
            accounts.runtime = { _, _ in
                reads += 1
                return nil
            }
            accounts.didCommit(try #require(URL(string: "https://example.com/")), in: persona, engine: .webKit)
            accounts.didCommit(try #require(URL(string: "https://www.google.com/search?q=arch")), in: persona, engine: .webKit)
            #expect(reads == 0)
            accounts.didCommit(try #require(URL(string: "https://docs.google.com/document/d/x/edit")), in: persona, engine: .webKit)
            #expect(reads == 1)
            #expect(accounts.currentIndex(in: persona) == 0)
        }
    }

    /// A typed address and an address a service changes in its page make the account they name current, so that the rule then keeps it: a typed `/u/0/` is no longer moved to the account that was current.
    @Test func anAddressTypedOrChangedInThePageMakesItsAccountCurrent() throws {
        try withStore { accounts, _, _ in
            let persona = UUID()
            accounts.setCurrentIndex(1, in: persona)
            let typed = try #require(URL(string: "https://play.google.com/console/u/0/"))
            #expect(GoogleAccountAddress.destination(for: typed, currentIndex: accounts.currentIndex(in: persona), source: .outside) != nil)
            #expect(accounts.adoptAccount(named: typed, in: persona))
            #expect(accounts.currentIndex(in: persona) == 0)
            #expect(GoogleAccountAddress.destination(for: typed, currentIndex: accounts.currentIndex(in: persona), source: .outside) == nil)
            // The same account again, an address without one, and another site change nothing.
            #expect(!accounts.adoptAccount(named: typed, in: persona))
            #expect(!accounts.adoptAccount(named: try #require(URL(string: "https://play.google.com/console/")), in: persona))
            #expect(!accounts.adoptAccount(named: try #require(URL(string: "https://example.com/u/3/")), in: persona))
            #expect(!accounts.adoptAccount(named: try #require(URL(string: "https://accounts.google.com/u/3/")), in: persona))
            // A service's own switch in the page names the new account; a bare address then goes to it.
            #expect(accounts.adoptAccount(named: try #require(URL(string: "https://play.google.com/console/u/1/developers")), in: persona))
            let bare = try #require(URL(string: "https://play.google.com/console/"))
            #expect(GoogleAccountAddress.destination(for: bare, currentIndex: accounts.currentIndex(in: persona), source: .outside)?.absoluteString
                    == "https://play.google.com/console/u/1/")
        }
    }

    @Test func aServiceThatDropsTheMovedAccountDoesNotMakeAnotherCurrent() throws {
        try withStore { accounts, _, _ in
            let persona = UUID()
            accounts.setCurrentIndex(2, in: persona)
            accounts.didCommit(try #require(URL(string: "https://example.google.com/u/0/home")), in: persona, engine: .webKit, requested: 2)
            #expect(accounts.currentIndex(in: persona) == 2)
            #expect(accounts.seenIndexes[persona]?.contains(0) == true)
            accounts.didCommit(try #require(URL(string: "https://example.google.com/u/0/home")), in: persona, engine: .webKit)
            #expect(accounts.currentIndex(in: persona) == 0)
        }
    }

    @Test func aTabNavigationKeepsTheAccountOnlyForItsOwnFirstRequest() throws {
        try withStore { accounts, _, defaults in
            let persona = UUID()
            accounts.setCurrentIndex(1, in: persona)
            let gmail = try #require(URL(string: "https://mail.google.com/mail/"))
            let outside = try #require(URL(string: "https://example.com/"))
            #expect(accounts.destination(for: EngineNavigationAction(url: gmail, disposition: .currentTab, isUserInitiated: true), from: outside, in: persona)?.absoluteString
                == "https://mail.google.com/mail/u/1/")
            #expect(accounts.destination(for: EngineNavigationAction(url: gmail, disposition: .currentTab, isUserInitiated: false, isRedirect: true), from: outside, in: persona) == nil)
            #expect(accounts.destination(for: EngineNavigationAction(url: gmail, disposition: .currentTab, isUserInitiated: false, isHistoryNavigation: true), from: outside, in: persona) == nil)
            #expect(accounts.destination(for: EngineNavigationAction(url: gmail, disposition: .newBackgroundTab, isUserInitiated: true), from: outside, in: persona) == nil)
            // The address field on a Google page counts as outside.
            let inbox = try #require(URL(string: "https://mail.google.com/mail/u/1/#inbox"))
            let first = try #require(URL(string: "https://mail.google.com/mail/u/0/"))
            #expect(accounts.destination(for: EngineNavigationAction(url: first, disposition: .currentTab, isUserInitiated: false, isAppLoad: true), from: inbox, in: persona) != nil)
            #expect(accounts.destination(for: EngineNavigationAction(url: first, disposition: .currentTab, isUserInitiated: true, isLinkActivation: true), from: inbox, in: persona) == nil)
            #expect(accounts.initialAddress(gmail, in: persona).absoluteString == "https://mail.google.com/mail/u/1/")
            // The switch in Settings turns it all off.
            defaults.set(false, forKey: GoogleAccounts.enabledKey)
            #expect(accounts.destination(for: EngineNavigationAction(url: gmail, disposition: .currentTab, isUserInitiated: true), from: outside, in: persona) == nil)
            #expect(accounts.initialAddress(gmail, in: persona) == gmail)
        }
    }
}

@Suite struct GoogleAccountListTests {
    /// Protocol buffer bytes as Google's `ListAccountsResponse` would carry them (`google_apis/gaia/list_accounts_response.proto`).
    private enum Proto {
        static func varint(_ value: UInt64) -> [UInt8] {
            var value = value, bytes: [UInt8] = []
            repeat {
                var byte = UInt8(value & 0x7F)
                value >>= 7
                if value != 0 { byte |= 0x80 }
                bytes.append(byte)
            } while value != 0
            return bytes
        }
        static func bytes(_ field: UInt64, _ data: [UInt8]) -> [UInt8] { varint(field << 3 | 2) + varint(UInt64(data.count)) + data }
        static func string(_ field: UInt64, _ text: String) -> [UInt8] { bytes(field, Array(text.utf8)) }
        static func bool(_ field: UInt64, _ value: Bool) -> [UInt8] { varint(field << 3) + [value ? 1 : 0] }
        static func account(email: String?, id: String?, valid: Bool? = nil, signedOut: Bool? = nil, extra: [UInt8] = []) -> [UInt8] {
            var fields: [UInt8] = []
            // Internal fields Chromium leaves unread come first, as a varint and a string.
            fields += varint(1 << 3) + [5] + string(2, "internal")
            if let email { fields += string(3, email) }
            if let valid { fields += bool(9, valid) }
            if let id { fields += string(10, id) }
            if let signedOut { fields += bool(14, signedOut) }
            fields += bool(15, true) + extra
            return bytes(1, fields)
        }
    }

    @Test func aResponseListsItsAccountsByTheirPlace() throws {
        let message = Proto.account(email: "first@example.com", id: "1") + Proto.account(email: "second@example.com", id: "2", valid: false)
            + Proto.account(email: "third@example.com", id: "3", valid: true, signedOut: true)
        let accounts = try #require(GoogleAccountList.parse(Data(message).base64EncodedString()))
        #expect(accounts == [
            GoogleAccount(index: 0, email: "first@example.com", isValid: true, isSignedOut: false),
            GoogleAccount(index: 1, email: "second@example.com", isValid: false, isSignedOut: false),
            GoogleAccount(index: 2, email: "third@example.com", isValid: true, isSignedOut: true),
        ])
    }

    @Test func anAccountWithoutAnEmailOrAnIdentifierIsSkippedButKeepsItsPlace() throws {
        let message = Proto.account(email: nil, id: "1") + Proto.account(email: "b@example.com", id: nil) + Proto.account(email: "c@example.com", id: "3")
        let accounts = try #require(GoogleAccountList.parse(Data(message).base64EncodedString()))
        #expect(accounts.map(\.index) == [2])
        #expect(accounts.map(\.email) == ["c@example.com"])
    }

    @Test func base64IsReadForgivingly() throws {
        let message = Proto.account(email: "a@example.com", id: "1")
        let encoded = Data(message).base64EncodedString()
        let urlSafe = encoded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        #expect(GoogleAccountList.parse(urlSafe)?.count == 1)
        #expect(GoogleAccountList.parse(" \(encoded)\n")?.count == 1)
        #expect(GoogleAccountList.parse("") == [])
    }

    @Test func anEmptyListHasNoAccounts() throws {
        #expect(GoogleAccountList.parse(Data(Proto.bool(2, true)).base64EncodedString()) == [])
    }

    @Test func somethingElseIsNoResponse() {
        #expect(GoogleAccountList.parse("<html><body>Sign in</body></html>") == nil)
        #expect(GoogleAccountList.parse(#"["gaia.l.a.r",[]]"#) == nil)
        // A field whose length runs past the end.
        #expect(GoogleAccountList.parse(Data([0x0A, 0x7F, 0x01]).base64EncodedString()) == nil)
    }

    @Test func theRequestIsChromiums() {
        #expect(GoogleAccountList.url.absoluteString == "https://accounts.google.com/ListAccounts?json=standard&laf=b64bin")
    }
}

/// The tab's and the preview's navigation policies, with pages that stand in for the engines' and report a new page's address before it loads, as Chromium does.
@Suite @MainActor struct GoogleAccountsPolicyTests {
    private func withAccounts(_ body: (GoogleAccounts, UUID) async throws -> Void) async throws {
        let suite = TestDefaults()
        defer { suite.remove() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite.name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = GoogleAccounts(directory: directory, defaults: suite.defaults)
        let persona = UUID()
        accounts.setCurrentIndex(1, in: persona)
        try await body(accounts, persona)
    }

    private func page(_ text: String?) -> UnloadedWebContents {
        UnloadedWebContents(url: text.flatMap(URL.init(string:)), title: "", engine: .chromium, state: nil)
    }

    private func link(_ text: String) throws -> EngineNavigationAction {
        EngineNavigationAction(url: try #require(URL(string: text)), disposition: .currentTab, isUserInitiated: true, isLinkActivation: true)
    }

    @Test func aNewTabsFirstRequestGoesByItsOpenerNotByTheAddressItWasMadeWith() async throws {
        try await withAccounts { accounts, persona in
            // The engine made the page at the link's address, which it reports before the page loads.
            let contents = page("https://mail.google.com/mail/u/0/")
            let tab = Tab(id: UUID(), webContents: contents, spaceID: nil, isPinned: false, personaID: persona)
            tab.googleAccounts = accounts
            let outside = page("https://example.com/")
            tab.opener = outside
            #expect(tab.webContents(contents, decidePolicyFor: try link("https://mail.google.com/mail/u/0/")) == .cancel)
            try await Task.sleep(for: .milliseconds(50))
            #expect(contents.url?.absoluteString == "https://mail.google.com/mail/u/1/")
            // From a Google page, account 0 is followed.
            let gmail = page("https://mail.google.com/mail/u/1/#inbox")
            tab.opener = gmail
            #expect(tab.webContents(contents, decidePolicyFor: try link("https://mail.google.com/mail/u/0/")) == .allow)
        }
    }

    @Test func aServiceLinkFromGmailKeepsTheAccountEvenIfTheServiceRedirectsToTheFirst() async throws {
        try await withAccounts { accounts, persona in
            let contents = page("https://mail.google.com/mail/u/1/#inbox")
            let tab = Tab(id: UUID(), webContents: contents, spaceID: nil, isPinned: false, personaID: persona)
            tab.googleAccounts = accounts
            tab.webContents(contents, didCommitDocumentAt: try #require(URL(string: "https://mail.google.com/mail/u/1/#inbox")))
            #expect(tab.webContents(contents, decidePolicyFor: try link("https://play.google.com/console")) == .cancel)
            try await Task.sleep(for: .milliseconds(50))
            #expect(contents.url?.absoluteString == "https://play.google.com/console/u/1/")
            // The load of the moved address goes ahead and keeps the request through its redirects.
            let moved = EngineNavigationAction(url: try #require(URL(string: "https://play.google.com/console/u/1/")), disposition: .currentTab, isUserInitiated: false, isAppLoad: true)
            #expect(tab.webContents(contents, decidePolicyFor: moved) == .allow)
            #expect(tab.googleAccountRequest == 1)
            // The service sent it to its first account: account 1 stays current.
            tab.webContents(contents, didCommitDocumentAt: try #require(URL(string: "https://play.google.com/console/u/0/developers")))
            #expect(accounts.currentIndex(in: persona) == 1)
            #expect(tab.googleAccountRequest == nil)
            // Google's own switcher going to account 0 afterwards still makes it current.
            #expect(tab.webContents(contents, decidePolicyFor: try link("https://play.google.com/console/u/0/")) == .allow)
            tab.webContents(contents, didCommitDocumentAt: try #require(URL(string: "https://play.google.com/console/u/0/")))
            #expect(accounts.currentIndex(in: persona) == 0)
        }
    }

    @Test func aPeekPreviewKeepsTheAccountOfItsLinksPage() async throws {
        try await withAccounts { accounts, persona in
            let contents = page("https://drive.google.com/drive/")
            let preview = PagePreview(webContents: contents, personaID: persona, requestedEngine: .chromium, openedURL: try #require(URL(string: "https://drive.google.com/drive/")))
            #expect(contents.navigationDelegate === preview)
            // Without the session's accounts, as in the Agents Persona, everything goes ahead.
            #expect(preview.webContents(contents, decidePolicyFor: try link("https://drive.google.com/drive/")) == .allow)
            preview.googleAccounts = accounts
            let outside = page("https://example.com/")
            preview.opener = outside
            #expect(preview.webContents(contents, decidePolicyFor: try link("https://drive.google.com/drive/")) == .cancel)
            try await Task.sleep(for: .milliseconds(50))
            #expect(contents.url?.absoluteString == "https://drive.google.com/drive/u/1/")
            // A Shift-clicked link's preview goes by the page whose link it shows; a new tab or window the page asks for goes ahead.
            preview.sourcePage = URL(string: "https://mail.google.com/mail/u/1/")
            #expect(preview.webContents(contents, decidePolicyFor: try link("https://drive.google.com/drive/u/0/")) == .allow)
            #expect(preview.webContents(contents, decidePolicyFor: EngineNavigationAction(url: try #require(URL(string: "https://drive.google.com/drive/")),
                                                                                         disposition: .newForegroundTab, isUserInitiated: true)) == .allow)
        }
    }
}
