// What a tab's prompt says and offers, apart from how a card draws it: who asks, what it asks, the words a page or server wrote, the fields, notes, and buttons, and which buttons Return and Escape press. `TabPromptContent` and `SitePermissionAnswers` build it, `TabPromptQueue` keeps it until the user answers, and `PromptCard` draws it.
import AppKit

/// What a prompt asks. VoiceOver names the card by it.
enum PromptKind: Equatable {
    case sitePermission, pageAlert, pageConfirm, pageTextInput, leavePage, signIn, openInApp, extensionAccess, extensionReload, clearSiteData, pageDownloads, notice
    /// Whether Arch gets the device frames that Device Preview has no images of (`DeviceFrameQuestion`).
    case deviceFrames
    /// A step of a page's passkey request on the Chromium engine, which the engine's next step or the request's end replaces (`Tab.webContents(_:showPasskeyStep:answer:)`).
    case passkey
    /// A step of a page's federated sign-in request on the Chromium engine, which the engine's next step or the request's end replaces (`Tab.webContents(_:showSignInStep:answer:)`).
    case federatedSignIn
    /// A page's file chooser, which waits in the tab's queue as the others do, and which Arch's open or save panel answers as a sheet on the window instead of a card (`PromptState.panel`).
    case fileChooser
    /// A question Arch asks about a whole window, or with no window, which a `WindowCard` shows over the window or in a small panel of its own.
    case windowQuestion

    /// A page's own `alert`, `confirm`, or `prompt`, which the engine cancels when a navigation the user starts goes ahead.
    var isPageDialog: Bool {
        switch self {
        case .pageAlert, .pageConfirm, .pageTextInput: true
        default: false
        }
    }

    /// A permission, file, or federated sign-in request belongs to the document that asked, including when its address reloads. A sign-in card that ends so dismisses its request, as the engine's own dialog closes when its page navigates.
    var endsWithDocument: Bool { self == .sitePermission || self == .fileChooser || self == .federatedSignIn }

    /// The first words VoiceOver reads for the card.
    var accessibilityName: String {
        switch self {
        case .sitePermission: localized("Website Permission")
        case .pageAlert, .pageConfirm, .pageTextInput: localized("Page Message")
        case .leavePage: localized("Leave Page")
        case .signIn: localized("Log In")
        case .openInApp: localized("Open in Another App")
        case .extensionAccess: localized("Extension Access")
        case .extensionReload: localized("Reload Page")
        case .clearSiteData: localized("Clear Site Data")
        case .pageDownloads: localized("Multiple Downloads")
        case .notice: localized("Notice")
        case .deviceFrames: localized("Device Frame")
        case .passkey: localized("Passkey")
        case .federatedSignIn: localized("Sign In")
        case .fileChooser: localized("Choose Files")
        case .windowQuestion: localized("Question")
        }
    }
}

/// The small picture at the start of the identity row.
enum PromptIcon: Equatable {
    case image(NSImage)
    case symbol(String)
}

/// Who asks. Arch writes it from the tab's address, the protection space, or the extension, never from page text.
struct PromptIdentity: Equatable {
    var icon: PromptIcon
    var name: String
    /// Whether the asker's connection is encrypted, which a lock shows.
    var isSecure: Bool
    /// A short label after the name, such as "Proxy" or "Chromium version".
    var tag: String? = nil
    /// Where the asker is, when that is not the tab's own site, such as "in example.com" for a frame from another site.
    var context: String? = nil
}

/// The color of a prompt's symbol and its tile, by what the prompt is about.
enum PromptTint: Equatable {
    /// An ordinary request; `camera`, `microphone`, and `screenCapture` take the colors macOS marks those devices in use with; `nearbyDevice` a phone or tablet the user signs in with; `destructive` an action that removes data; `warning` a notice that something went wrong; `caution` the warning triangle, which keeps its system colors.
    case accent, camera, microphone, screenCapture, nearbyDevice, destructive, warning, caution, neutral
}

/// The picture beside the title: a symbol on a tinted tile, or another app's icon.
enum PromptGlyph: Equatable {
    case symbol(String, tint: PromptTint, label: String)
    case appIcon(NSImage, label: String)
}

/// Words that a page or server wrote, which the card keeps apart from Arch's own and shows verbatim. A very long text ends at `maximumLength` characters with an ellipsis.
struct PageAuthoredText: Equatable {
    static let maximumLength = 10_000

    /// Arch's words before the text, such as "The website says".
    var caption: String?
    var text: String
    /// Who wrote the text when it is not the asker that the identity row names, as an embedded page of another site, which VoiceOver names instead.
    var author: String?

    init(caption: String? = nil, text: String, author: String? = nil) {
        self.caption = caption
        self.text = text.count > Self.maximumLength ? String(text.prefix(Self.maximumLength)) + "\u{2026}" : text
        self.author = author
    }
}

/// A line below the fields that says what follows from the answer or what went wrong.
struct PromptNote: Equatable, Identifiable {
    /// Whether the note informs, warns, or reports an error, which sets its symbol's color.
    enum Tone: Equatable {
        case info, warning, error
    }

    var id: String
    var symbol: String
    var text: String
    var tone: Tone
}

/// A text field the user fills in before answering.
struct PromptField: Equatable, Identifiable {
    /// The kind of field, which picks a plain or secure text field and the content type that password managers read. A security key's PIN is secure without a content type, so that no password manager offers a password for it.
    enum Kind: Equatable {
        case text, userName, password, pin
        /// A pop-up button with these options, whose value is the chosen option's index as text.
        case choice([String])
    }

    var id: String
    var kind: Kind
    /// The placeholder and the name VoiceOver reads.
    var label: String
    /// The text the field starts with, which AppKit selects as the field takes the focus, so that typing replaces it.
    var initialValue: String
    /// Shows `label` above the field, for a field whose text starts filled in, so its placeholder would not show, or a pop-up button.
    var showsLabel = false
}

/// One of the choices a prompt lists, such as the accounts that hold a passkey for a site. Picking it answers the prompt with its `id` as the button.
struct PromptChoice: Equatable, Identifiable {
    var id: String
    var symbol: String
    var title: String
    /// A second line, such as an account's display name.
    var detail: String?
    /// A picture drawn round in place of `symbol`, such as an account's.
    var image: NSImage? = nil
}

/// A picture the user acts on, such as a QR code to scan with a phone, drawn at its size below the message.
struct PromptPicture: Equatable {
    var image: NSImage
    /// What VoiceOver reads for the picture.
    var label: String
}

/// One button of a prompt card; the prompt's answer names it by `id`.
struct PromptButton: Equatable, Identifiable {
    var id: String
    var title: String
    /// Drawn in the system's destructive style; Return never presses it.
    var isDestructive = false
    /// Stays dimmed for `PromptArming.delay` after the card shows, so that a key pressed for the page does not grant anything.
    var needsArming = false
    /// Does something other than answer the question, such as Open System Settings, so the card sets it apart at the leading edge.
    var isAlternative = false
    /// The field that must hold more than spaces for the button to act, as Create needs a Persona's name; it stays dimmed until then.
    var requiredFieldID: String? = nil
}

/// One prompt as a card shows it. Buttons go left to right, the default one last; an alternative one goes first.
struct PromptContent: Equatable {
    /// How the card shows `message`: as sentences, or as a file path that truncates in the middle and shows whole in its tooltip.
    enum MessageStyle: Equatable {
        case text, path
    }

    var kind: PromptKind
    var identity: PromptIdentity
    var glyph: PromptGlyph?
    /// Arch's question. A page's own dialog has none, and its identity row heads the card instead.
    var title: String?
    var message: String?
    var messageStyle = MessageStyle.text
    var pageText: PageAuthoredText?
    var items: [String] = []
    var picture: PromptPicture?
    /// Rows the user picks one of as the answer, between the message and the fields.
    var choices: [PromptChoice] = []
    var fields: [PromptField] = []
    /// The field that takes focus when the card does, or nil for the card itself, from which the user clicks or tabs into a field.
    var focusedFieldID: String?
    var notes: [PromptNote] = []
    var buttons: [PromptButton]
    var defaultButtonID: String?
    var cancelButtonID: String?
    /// Shakes once as it shows, as after a failed login.
    var shakesOnArrival = false
    /// Whether the page waits for the answer: the card dims the page, takes its events and keys, and comes before the tab's prompts that do not. A prompt that does not, as a sign-in that a page offers by itself, shows at the pane's top trailing corner while the page goes on working, waits behind the tab's other prompts, and takes the keys only when the user clicks it (`PanePromptLayer`).
    var blocksPage = true
    /// Whether the title wraps to more lines, as a window card's question does, where a page's prompt keeps one line.
    var wrapsTitle = false

    /// The content with one choice, field, note, and button for each identifier, the first of each. The card lists its parts by identifier and an answer names its button or choice and its fields by identifier, so two parts with one identifier would draw as one, share their text, or answer for each other.
    func keepingFirstOfEachID() -> PromptContent {
        var content = self
        content.choices = Self.firstOfEachID(choices)
        content.fields = Self.firstOfEachID(fields)
        content.notes = Self.firstOfEachID(notes)
        content.buttons = Self.firstOfEachID(buttons)
        return content
    }

    private static func firstOfEachID<Part: Identifiable>(_ parts: [Part]) -> [Part] where Part.ID == String {
        var seen = Set<String>()
        return parts.filter { seen.insert($0.id).inserted }
    }
}

/// The button the user chose and what the fields held.
struct PromptAnswer: Equatable {
    var buttonID: String
    var fieldValues: [String: String] = [:]
}

/// How a prompt ended. `.dismissed` means without the user: its tab closed or switched engines, a navigation ended a page dialog, the user closed the tab, or Arch quit.
enum PromptResponse: Equatable {
    case answered(PromptAnswer)
    case dismissed

    /// The button the user chose, or nil for a prompt that ended without the user.
    var buttonID: String? {
        if case let .answered(answer) = self { return answer.buttonID }
        return nil
    }
}
