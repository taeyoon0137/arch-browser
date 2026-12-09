// The card of each step of a page's passkey request on Chromium, and of one WebKit cannot make, and what its answers mean: choices answer with their index in Arch's words, a PIN goes on only after the card's own checks, errors offer Try Again only where the engine allows, and a card that ended without the user cancels the request.
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@Suite struct PasskeyPromptContentTests {
    private static let site = PromptIdentity(icon: .symbol("globe"), name: "example.com", isSecure: true)

    private static func answered(_ id: String, _ values: [String: String] = [:]) -> PromptResponse {
        .answered(PromptAnswer(buttonID: id, fieldValues: values))
    }

    @Test func choicesShowAccountNamesBesideArchsWordsAndTheEnginesNameOnlyForAnUnknownWay() {
        let step = EnginePasskeyStep(kind: .selectMechanism, relyingPartyID: "example.com",
                                     choices: [.init(name: "ada", detail: "Ada Lovelace", kind: .passkey, store: .iCloudKeychain), .init(name: "grace", kind: .passkey),
                                               .init(name: "USB security key", kind: .securityKey), .init(name: "Phone", kind: .device),
                                               .init(name: "Engine profile", kind: .browserProfile), .init(name: "Engine service", kind: .cloudService),
                                               .init(name: "Engine store", kind: .other), .init(name: "", kind: .other),
                                               .init(name: "ada@example.com", kind: .password), .init(name: "", kind: .password)],
                                     canStartOver: true)
        let content = TabPromptContent.passkey(step, identity: Self.site)
        #expect(content.kind == .passkey)
        #expect(content.choices.map(\.title) == ["ada", "grace", "Security key", "Phone or tablet", "Arch on this Mac", "Passkey service", "Engine store", "Another way", "ada@example.com", "Use a saved password"])
        #expect(content.choices.map(\.detail) == ["Ada Lovelace \u{00B7} Apple Passwords", nil, nil, "Scan a QR code", "Kept on this Mac only", "Kept by an account you signed in to", nil, nil, "Saved password", nil])
        #expect(content.buttons.map(\.id) == ["startOver", "cancel"] && content.cancelButtonID == "cancel")
        #expect(TabPromptContent.passkeyAnswer(Self.answered(content.choices[3].id)) == .select(3))
        #expect(TabPromptContent.passkeyAnswer(Self.answered("startOver")) == .startOver)
        #expect(TabPromptContent.passkeyAnswer(Self.answered("cancel")) == .cancel)
        #expect(TabPromptContent.passkeyAnswer(.dismissed) == .cancel)
    }

    @Test func aPINGoesOnOnlyAfterTheCardsOwnChecks() {
        let entry = EnginePasskeyStep(kind: .pinEntry, relyingPartyID: "example.com", attemptsLeft: 3, pinError: .wrongPIN, canStartOver: true)
        let entryCard = TabPromptContent.passkey(entry, identity: Self.site)
        #expect(entryCard.fields.map(\.kind) == [.pin] && entryCard.focusedFieldID == "pin" && entryCard.defaultButtonID == "continue")
        #expect(entryCard.notes.map(\.id) == ["pin", "attempts"] && entryCard.shakesOnArrival)
        #expect(TabPromptContent.passkeyPINProblem(Self.answered("continue", ["pin": ""]), step: entry) == .empty)
        #expect(TabPromptContent.passkeyPINProblem(Self.answered("continue", ["pin": "1234"]), step: entry) == nil)
        #expect(TabPromptContent.passkeyAnswer(Self.answered("continue", ["pin": "1234"])) == .pin("1234"))

        let setup = EnginePasskeyStep(kind: .pinSetup, relyingPartyID: "example.com", minimumPINLength: 6)
        #expect(TabPromptContent.passkey(setup, identity: Self.site).fields.map(\.id) == ["pin", "confirmation"])
        #expect(TabPromptContent.passkeyPINProblem(Self.answered("continue", ["pin": "12345", "confirmation": "12345"]), step: setup) == .tooShort)
        #expect(TabPromptContent.passkeyPINProblem(Self.answered("continue", ["pin": "123456", "confirmation": "654321"]), step: setup) == .mismatch)
        #expect(TabPromptContent.passkeyPINProblem(Self.answered("continue", ["pin": "123456", "confirmation": "123456"]), step: setup) == nil)
        #expect(TabPromptContent.passkeyPINProblem(Self.answered("cancel"), step: setup) == nil)
        let refused = TabPromptContent.passkey(setup, problem: .mismatch, identity: Self.site)
        #expect(refused.notes.first?.tone == .error && refused.shakesOnArrival)
    }

    @Test func errorsOfferTryAgainOnlyWhereTheEngineAllows() {
        let retry = TabPromptContent.passkey(EnginePasskeyStep(kind: .error(.keyNotRegistered), relyingPartyID: "example.com", canStartOver: true), identity: Self.site)
        #expect(retry.buttons.map(\.id) == ["cancel", "startOver"] && retry.defaultButtonID == "startOver")
        let closeOnly = TabPromptContent.passkey(EnginePasskeyStep(kind: .error(.timedOut), relyingPartyID: "example.com"), identity: Self.site)
        #expect(closeOnly.buttons.map(\.id) == ["cancel"])
    }

    @Test func aWaitingRequestOffersOnlyCancel() {
        let content = TabPromptContent.passkey(EnginePasskeyStep(kind: .waiting, relyingPartyID: "example.com", canStartOver: true), identity: Self.site)
        #expect(content.buttons.map(\.id) == ["cancel"] && content.cancelButtonID == "cancel")
        #expect(content.choices.isEmpty && content.fields.isEmpty)
    }

    @Test func aQRCodeShowsAsAPictureWithTheSecurityKeyNote() {
        let step = EnginePasskeyStep(kind: .qrCode, relyingPartyID: "example.com", qrCode: "FIDO:/1234", acceptsSecurityKey: true)
        let content = TabPromptContent.passkey(step, identity: Self.site)
        #expect(content.picture != nil)
        #expect((content.picture?.image.size.width ?? 0) > 0)
        #expect(content.notes.map(\.id) == ["securityKey"])
    }

    @Test func aRequestWebKitCannotMakeOffersChromiumOnlyWhereTheTabCanMove() {
        let step = EnginePasskeyStep(kind: .unavailable, relyingPartyID: "example.com")
        let offered = TabPromptContent.passkey(step, identity: Self.site, offersChromium: true)
        #expect(offered.title == "Sign in to example.com with a passkey")
        #expect(offered.buttons.map(\.id) == ["cancel", TabPromptContent.chromiumButtonID] && offered.defaultButtonID == TabPromptContent.chromiumButtonID)
        #expect(TabPromptContent.passkeyChoosesChromium(Self.answered(TabPromptContent.chromiumButtonID)))
        #expect(!TabPromptContent.passkeyChoosesChromium(Self.answered("cancel")) && !TabPromptContent.passkeyChoosesChromium(.dismissed))
        #expect(TabPromptContent.passkeyAnswer(Self.answered(TabPromptContent.chromiumButtonID)) == .cancel)
        let registration = EnginePasskeyStep(kind: .unavailable, isRegistration: true, relyingPartyID: "example.com")
        let plain = TabPromptContent.passkey(registration, identity: Self.site)
        #expect(plain.title == "Save a new passkey for example.com")
        #expect(plain.buttons.map(\.id) == ["cancel"] && plain.buttons.first?.title == "Close")
    }
}
