// The card of each step of a page's federated sign-in request on Chromium and what its answers mean: accounts answer with their index, provider rows and Continue sign in to a provider, an error offers More Details only when the provider has a page about it, and a card that ended without the user cancels the request.
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@Suite struct SignInPromptContentTests {
    private static let site = PromptIdentity(icon: .symbol("globe"), name: "example.com", isSecure: true)

    private static func answered(_ id: String) -> PromptResponse {
        .answered(PromptAnswer(buttonID: id))
    }

    @Test func accountsShowTheirNamesAndPicturesAndARowForAnotherAccount() {
        let picture = NSImage(size: NSSize(width: 4, height: 4))
        let step = EngineSignInStep(kind: .accounts, relyingParty: "example.com",
                                    accounts: [.init(name: "Ada Lovelace", identifier: "ada@example.org", picture: picture, isReturning: true),
                                               .init(name: "", identifier: "grace@example.org")],
                                    providers: [.init(name: "Provider", canSignIn: true)])
        let content = TabPromptContent.signIn(step, identity: Self.site)
        #expect(content.kind == .federatedSignIn)
        #expect(content.title == "Sign in to example.com with Provider")
        #expect(content.choices.map(\.title) == ["Ada Lovelace", "grace@example.org", "Use another account"])
        #expect(content.choices.map(\.detail) == ["ada@example.org", nil, nil])
        #expect(content.choices[0].image === picture && content.choices[1].image == nil)
        // An account that would sign up shares its details with the site.
        #expect(content.notes.map(\.id) == ["disclosure"])
        #expect(TabPromptContent.signInAnswer(Self.answered(content.choices[1].id)) == .selectAccount(1))
        #expect(TabPromptContent.signInAnswer(Self.answered(content.choices[2].id)) == .signIn(provider: 0))
        #expect(TabPromptContent.signInAnswer(Self.answered("cancel")) == .cancel)
        #expect(TabPromptContent.signInAnswer(.dismissed) == .dismiss)
        #expect(content.blocksPage)
    }

    /// A request that the page started by itself leaves the page working, and its verifying step, which signs in by itself, offers only Close.
    @Test func aRequestThePageStartedLeavesThePageWorking() {
        let accounts = EngineSignInStep(kind: .accounts, isActiveMode: false, relyingParty: "example.com",
                                        accounts: [.init(name: "Ada", identifier: "ada@example.org", isReturning: true)], providers: [.init(name: "Provider")])
        let content = TabPromptContent.signIn(accounts, identity: Self.site)
        #expect(!content.blocksPage && content.choices.map(\.title) == ["Ada"])
        #expect(content.buttons.map(\.id) == ["cancel"] && content.cancelButtonID == "cancel")

        let verifying = TabPromptContent.signIn(EngineSignInStep(kind: .verifying, isActiveMode: false, relyingParty: "example.com",
                                                                 accounts: [.init(name: "Ada", identifier: "ada@example.org")]), identity: Self.site)
        #expect(!verifying.blocksPage && verifying.message == "Signing in as Ada.")
        #expect(verifying.buttons.map(\.title) == ["Close"])
        #expect(TabPromptContent.signInAnswer(Self.answered("cancel")) == .cancel)
    }

    @Test func aProviderWithoutAccountsOffersToContinueWithIt() {
        let step = EngineSignInStep(kind: .accounts, relyingParty: "example.com", context: .signUp,
                                    accounts: [.init(name: "Ada", identifier: "ada@one.example", isReturning: true, provider: 0)],
                                    providers: [.init(name: "One", canSignIn: false), .init(name: "Two", canSignIn: true)])
        let content = TabPromptContent.signIn(step, identity: Self.site)
        #expect(content.title == "Choose an account for example.com")
        #expect(content.choices.map(\.title) == ["Ada", "Continue with Two"])
        #expect(content.choices[0].detail == "ada@one.example \u{00B7} One")
        #expect(content.notes.isEmpty)
        #expect(TabPromptContent.signInAnswer(Self.answered(content.choices[1].id)) == .signIn(provider: 1))
    }

    @Test func signedOutOffersContinueAndErrorsOfferDetailsOnlyWithAPage() {
        let signedOut = TabPromptContent.signIn(EngineSignInStep(kind: .signedOut, relyingParty: "example.com", providers: [.init(name: "Provider", canSignIn: true)]),
                                                identity: Self.site)
        #expect(signedOut.buttons.map(\.id) == ["cancel", "signIn"] && signedOut.defaultButtonID == "signIn")
        #expect(TabPromptContent.signInAnswer(Self.answered("signIn")) == .signIn(provider: 0))

        let withPage = TabPromptContent.signIn(EngineSignInStep(kind: .error, relyingParty: "example.com", providers: [.init(name: "Provider")],
                                                                errorCode: "access_denied", hasErrorDetails: true), identity: Self.site)
        #expect(withPage.buttons.map(\.id) == ["details", "cancel"])
        #expect(withPage.message == "The account\u{2019}s provider refused access.")
        #expect(TabPromptContent.signInAnswer(Self.answered("details")) == .showErrorDetails)

        let withoutPage = TabPromptContent.signIn(EngineSignInStep(kind: .error, relyingParty: "example.com", providers: [.init(name: "Provider")]), identity: Self.site)
        #expect(withoutPage.buttons.map(\.id) == ["cancel"])
        // Close on the error card is the user's close, which the engine answers as acknowledged, without holding the site back.
        #expect(TabPromptContent.signInAnswer(Self.answered("cancel")) == .cancel)
    }

    /// A sign-in card that the page started by itself waits on the session's queue without marking its tab, and a new document dismisses it, which ends the request without holding the site back.
    @MainActor @Test func aNewDocumentDismissesTheSignInCard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let tab = session.openTab(url: URL(string: "https://example.com/"), in: space.id, select: false)
        var answers: [EngineSignInAnswer] = []
        let step = EngineSignInStep(kind: .accounts, isActiveMode: false, relyingParty: "example.com", accounts: [.init(name: "Ada", identifier: "ada@example.org")])
        #expect(tab.webContents(tab.webContents, showSignInStep: step) { answers.append($0) })
        let card = try #require(session.prompts.current(for: tab.id))
        #expect(card.content.kind == .federatedSignIn && !session.prompts.hasPrompt(for: tab.id))
        tab.webContents(tab.webContents, didCommitDocumentAt: URL(string: "https://example.com/next"))
        #expect(!session.prompts.contains(card.id) && answers == [.dismiss])
    }
}
