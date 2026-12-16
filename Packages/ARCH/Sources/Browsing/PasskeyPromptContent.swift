// The card of each step of a page's passkey request on the Chromium engine, and of a request the WebKit engine cannot make, in Arch's words, and what each answer means for the engine. The engine's names appear only for an account and for a way Arch has no words of its own for.
import AppKit
import ARCHEngine
import CoreImage

extension TabPromptContent {
    /// A problem with the PIN the user typed that the card catches before the engine sees it.
    enum PasskeyPINProblem: Equatable {
        /// The field was empty; the card shows again as it was.
        case empty
        /// The new PIN has fewer characters than the step's minimum.
        case tooShort
        /// The new PIN and its confirmation differ.
        case mismatch
    }

    /// The card of a passkey step, under the page's identity. `problem` is what was wrong with the PIN the user typed on this step before. `offersChromium` adds Continue in Chromium to an `unavailable` step, which moves the tab to Chromium for the passkey and back once it finishes (`Tab.webContents(_:showPasskeyStep:answer:)`).
    static func passkey(_ step: EnginePasskeyStep, problem: PasskeyPINProblem? = nil, identity: PromptIdentity, offersChromium: Bool = false) -> PromptContent {
        let site = step.relyingPartyID
        let cancel = PromptButton(id: "cancel", title: localized("Cancel"))
        let otherOptions = step.canStartOver ? [PromptButton(id: "startOver", title: localized("Other Options"), isAlternative: true)] : []
        var content = PromptContent(kind: .passkey, identity: identity, buttons: [cancel], cancelButtonID: "cancel")
        switch step.kind {
        case .selectAccount:
            content.glyph = .symbol("person.badge.key.fill", tint: .accent, label: localized("Passkey"))
            content.title = localized("Choose a passkey for \(site)")
            content.choices = choices(of: step)
            content.buttons = otherOptions + [cancel]
        case .selectMechanism:
            content.glyph = .symbol("person.badge.key.fill", tint: .accent, label: localized("Passkey"))
            content.title = step.isRegistration ? localized("Save a new passkey for \(site)") : localized("Sign in to \(site) with a passkey")
            content.message = step.isRegistration ? localized("Choose where to keep the new passkey.") : localized("Choose where your passkey is.")
            content.choices = choices(of: step)
            content.buttons = otherOptions + [cancel]
        case .securityKey:
            content.glyph = .symbol("key.fill", tint: .accent, label: localized("Security Key"))
            content.title = localized("Plug in your security key")
            content.message = localized("Then touch its button or sensor.")
            content.buttons = otherOptions + [cancel]
        case .touchAgain:
            content.glyph = .symbol("touchid", tint: .accent, label: localized("Security Key"))
            content.title = localized("Touch the security key once more")
            content.message = localized("One more touch finishes the request.")
            content.notes = attemptsNote(step)
        case .qrCode:
            content.glyph = .symbol("qrcode", tint: .accent, label: localized("QR Code"))
            content.title = localized("Scan with your phone or tablet")
            content.message = localized("Scan this QR code with the camera of the phone or tablet that has your passkey.")
            content.picture = step.qrCode.flatMap(qrImage).map { PromptPicture(image: $0, label: localized("QR code to scan with a phone or tablet")) }
            if step.acceptsSecurityKey {
                content.notes = [PromptNote(id: "securityKey", symbol: "key.fill", text: localized("You can also insert your security key."), tone: .info)]
            }
            content.buttons = otherOptions + [cancel]
        case .deviceConnecting:
            content.glyph = .symbol("iphone.radiowaves.left.and.right", tint: .accent, label: localized("Phone or Tablet"))
            content.title = localized("Reaching your phone or tablet")
            content.message = localized("Keep it near this Mac.")
        case .deviceConnected:
            content.glyph = .symbol("iphone", tint: .nearbyDevice, label: localized("Phone or Tablet"))
            content.title = localized("Go on with your phone or tablet")
            content.message = localized("Follow what it shows to finish.")
        case .pinEntry:
            content.glyph = .symbol("lock.fill", tint: .accent, label: localized("Security Key PIN"))
            content.title = localized("Enter your security key\u{2019}s PIN")
            content.fields = [PromptField(id: "pin", kind: .pin, label: localized("PIN"), initialValue: "")]
            content.focusedFieldID = "pin"
            content.notes = pinNotes(step, problem: problem) + attemptsNote(step)
            content.buttons = otherOptions + [cancel, PromptButton(id: "continue", title: localized("Continue"))]
            content.defaultButtonID = "continue"
            content.shakesOnArrival = step.pinError == .wrongPIN
        case .pinSetup:
            content.glyph = .symbol("lock.fill", tint: .accent, label: localized("Security Key PIN"))
            content.title = localized("Create a PIN for your security key")
            content.message = localized("Use at least \(step.minimumPINLength) characters.")
            content.fields = [PromptField(id: "pin", kind: .pin, label: localized("PIN"), initialValue: ""),
                              PromptField(id: "confirmation", kind: .pin, label: localized("Confirm PIN"), initialValue: "")]
            content.focusedFieldID = "pin"
            content.notes = pinNotes(step, problem: problem)
            content.buttons = otherOptions + [cancel, PromptButton(id: "continue", title: localized("Continue"))]
            content.defaultButtonID = "continue"
            content.shakesOnArrival = problem == .mismatch || problem == .tooShort
        case .waiting:
            content.glyph = .symbol("hourglass", tint: .accent, label: localized("Passkey"))
            content.title = localized("Working on your passkey")
            content.message = localized("This can take a moment. Answer any request from your security key or from macOS.")
        case .unavailable:
            content.glyph = .symbol("person.badge.key.fill", tint: .accent, label: localized("Passkey"))
            content.title = step.isRegistration ? localized("Save a new passkey for \(site)") : localized("Sign in to \(site) with a passkey")
            if offersChromium {
                content.message = localized("WebKit tabs can\u{2019}t use passkeys. Continue in Chromium opens this page in Chromium, where you use your passkey again; the tab returns to WebKit when you finish.")
                content.buttons = [cancel, PromptButton(id: chromiumButtonID, title: localized("Continue in Chromium"))]
                content.defaultButtonID = chromiumButtonID
            } else {
                content.message = localized("WebKit tabs can\u{2019}t use passkeys. Open this page in a Chromium tab to use one.")
                content.buttons = [PromptButton(id: "cancel", title: localized("Close"))]
            }
        case let .error(failure):
            let words = failureWords(failure, site: site)
            content.glyph = .symbol("exclamationmark.triangle.fill", tint: .caution, label: localized("Passkey"))
            content.title = words.title
            content.message = words.message
            let close = PromptButton(id: "cancel", title: localized("Close"))
            if step.canStartOver {
                content.buttons = [close, PromptButton(id: "startOver", title: localized("Try Again"))]
                content.defaultButtonID = "startOver"
            } else {
                content.buttons = [close]
            }
        }
        return content
    }

    /// The PIN the user typed on a PIN step when the card should show again instead of answering: an empty field, or for a new PIN, one shorter than the minimum or unlike its confirmation. Lengths count Unicode scalars, as security keys do.
    static func passkeyPINProblem(_ response: PromptResponse, step: EnginePasskeyStep) -> PasskeyPINProblem? {
        guard case let .answered(answer) = response, answer.buttonID == "continue" else { return nil }
        let pin = answer.fieldValues["pin"] ?? ""
        switch step.kind {
        case .pinEntry:
            return pin.isEmpty ? .empty : nil
        case .pinSetup:
            if pin.isEmpty { return .empty }
            if pin.unicodeScalars.count < step.minimumPINLength { return .tooShort }
            return pin == answer.fieldValues["confirmation"] ? nil : .mismatch
        default:
            return nil
        }
    }

    /// A choice picks it, Continue gives the PIN, Other Options and Try Again start over, and anything else, including a card that ended without the user, cancels the request.
    static func passkeyAnswer(_ response: PromptResponse) -> EnginePasskeyAnswer {
        guard case let .answered(answer) = response else { return .cancel }
        if answer.buttonID.hasPrefix(choicePrefix), let index = Int(answer.buttonID.dropFirst(choicePrefix.count)) { return .select(index) }
        switch answer.buttonID {
        case "continue": return .pin(answer.fieldValues["pin"] ?? "")
        case "startOver": return .startOver
        default: return .cancel
        }
    }

    private static let choicePrefix = "choice-"
    /// The button of an `unavailable` step that hands the request to Chromium.
    static let chromiumButtonID = "chromium"

    /// Whether the user chose Continue in Chromium.
    static func passkeyChoosesChromium(_ response: PromptResponse) -> Bool {
        if case let .answered(answer) = response { return answer.buttonID == chromiumButtonID }
        return false
    }

    /// An account's passkey shows its user name, its display name, and where it is kept, and a saved password its account's user name; the other ways show Arch's words, or the engine's name for a way Arch has none for.
    private static func choices(of step: EnginePasskeyStep) -> [PromptChoice] {
        step.choices.enumerated().map { index, choice in
            let id = "\(choicePrefix)\(index)"
            switch choice.kind {
            case .passkey:
                let detail = [choice.detail, choice.store.flatMap(storeWords) ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
                return PromptChoice(id: id, symbol: "person.crop.circle", title: choice.name.isEmpty ? localized("Passkey") : choice.name, detail: detail.isEmpty ? nil : detail)
            case .securityKey:
                return PromptChoice(id: id, symbol: "key.fill", title: localized("Security key"))
            case .device:
                return PromptChoice(id: id, symbol: "iphone", title: localized("Phone or tablet"), detail: localized("Scan a QR code"))
            case .browserProfile:
                return PromptChoice(id: id, symbol: "laptopcomputer", title: localized("Arch on this Mac"), detail: localized("Kept on this Mac only"))
            case .iCloudKeychain:
                return PromptChoice(id: id, symbol: "key.icloud", title: localized("Apple Passwords"), detail: localized("Synced with iCloud Keychain"))
            case .cloudService:
                return PromptChoice(id: id, symbol: "cloud", title: localized("Passkey service"), detail: localized("Kept by an account you signed in to"))
            case .password:
                return choice.name.isEmpty
                    ? PromptChoice(id: id, symbol: "ellipsis.rectangle", title: localized("Use a saved password"))
                    : PromptChoice(id: id, symbol: "ellipsis.rectangle", title: choice.name, detail: localized("Saved password"))
            case .other:
                return PromptChoice(id: id, symbol: "ellipsis.circle", title: choice.name.isEmpty ? localized("Another way") : choice.name)
            }
        }
    }

    /// Where a passkey is kept, in Arch's words.
    private static func storeWords(_ store: EnginePasskeyStep.Choice.Kind) -> String? {
        switch store {
        case .device: localized("On a phone or tablet")
        case .browserProfile: localized("Arch on this Mac")
        case .iCloudKeychain: localized("Apple Passwords")
        case .cloudService: localized("Passkey service")
        default: nil
        }
    }

    private static func attemptsNote(_ step: EnginePasskeyStep) -> [PromptNote] {
        guard let attempts = step.attemptsLeft else { return [] }
        return [PromptNote(id: "attempts", symbol: "exclamationmark.circle", text: localized("Attempts left: \(attempts)"), tone: .warning)]
    }

    /// What was wrong with the PIN: the card's own check first, then the engine's.
    private static func pinNotes(_ step: EnginePasskeyStep, problem: PasskeyPINProblem?) -> [PromptNote] {
        let text: String? = switch problem {
        case .mismatch: localized("The PINs don\u{2019}t match.")
        case .tooShort: localized("The PIN is too short.")
        case .empty, nil:
            switch step.pinError {
            case .wrongPIN: localized("The PIN was incorrect.")
            case .tooShort: localized("The PIN is too short.")
            case .invalidCharacters: localized("The PIN contains characters that aren\u{2019}t allowed.")
            case .sameAsCurrent: localized("Choose a PIN different from the current one.")
            case .internalVerificationLocked: localized("Your fingerprint couldn\u{2019}t be used, so enter the PIN instead.")
            case nil: nil
            }
        }
        guard let text else { return [] }
        let isOwnCheck = problem == .mismatch || problem == .tooShort
        let tone: PromptNote.Tone = !isOwnCheck && step.pinError == .internalVerificationLocked ? .info : .error
        return [PromptNote(id: "pin", symbol: tone == .error ? "xmark.octagon.fill" : "info.circle", text: text, tone: tone)]
    }

    private static func failureWords(_ failure: EnginePasskeyStep.Failure, site: String) -> (title: String, message: String) {
        switch failure {
        case .noPasskeys:
            (localized("No passkey found"), localized("None of your passkeys is for \(site)."))
        case .noTransports:
            (localized("No way to use a passkey"), localized("None of the ways this website accepts is available on this Mac."))
        case .timedOut:
            (localized("The passkey request ran out of time"), localized("The website stopped waiting. Try again from the page."))
        case .keyNotRegistered:
            (localized("This security key isn\u{2019}t registered"), localized("It has no passkey for \(site). Try another security key."))
        case .keyAlreadyRegistered:
            (localized("This security key is already registered"), localized("It already has a passkey for \(site). Try another security key."))
        case .missingCapability:
            (localized("This security key can\u{2019}t be used"), localized("It doesn\u{2019}t support what \(site) asks for."))
        case .storageFull:
            (localized("This security key can\u{2019}t be used"), localized("It has no room for another passkey."))
        case .pinSoftBlocked:
            (localized("Too many incorrect PINs"), localized("Remove your security key, insert it again, and try again."))
        case .pinHardBlocked:
            (localized("The security key locked itself"), localized("It took too many incorrect PINs. Reset the security key to use it again."))
        case .keyRemoved:
            (localized("Security key removed"), localized("Insert your security key and try again."))
        case .deviceFailed:
            (localized("Couldn\u{2019}t connect to your device"), localized("Keep your phone or tablet nearby and try again."))
        case .unrecognized:
            (localized("Passkey not recognized"), localized("Try another passkey or security key."))
        }
    }

    /// The QR code as black squares on white with a white margin, at 4 points a module, which phones read in either appearance.
    private static func qrImage(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, let code = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let scale: CGFloat = 4
        let margin: CGFloat = 12
        let size = NSSize(width: output.extent.width * scale + margin * 2, height: output.extent.height * scale + margin * 2)
        return NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.interpolationQuality = .none
            context.draw(code, in: rect.insetBy(dx: margin, dy: margin))
            return true
        }
    }
}
