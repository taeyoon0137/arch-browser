// The page reader and question popover show a reply as text with inline Markdown, its model, tokens, and estimated cost.
// They also show AI errors with one action each, plus a notice and switch when AI is off for a site.
import Agent
import AI
import Controls
import SwiftUI

/// One question and its reply.
struct PageExchangeView: View {
    let exchange: PageConversation.Exchange
    let assistant: PageAssistant
    /// The tab whose page the question was about, whose window and Persona open the reply's links.
    let tab: Tab
    /// The page the question was about, for Allow AI on This Site.
    let pageURL: URL?
    /// The popover shows the selected text above its field instead.
    var showsSelection = true
    /// Clears the conversation and asks the question again on its own, for a question that went out with earlier ones and was too long for the model. The popover asks each question on its own and passes none.
    var startOver: (() -> Void)? = nil
    let retry: () -> Void
    @ObservedObject private var settings = AIService.shared.settings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(exchange.title)
                .font(.system(size: 13, weight: .semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if showsSelection, let selection = exchange.selection {
                SelectionQuote(text: selection.text)
            }
            if !exchange.reply.isEmpty {
                Text(PageReply.text(exchange.reply))
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            status
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { assistant.openLink($0, from: tab) })
    }

    @ViewBuilder private var status: some View {
        switch exchange.state {
        case .readingPage:
            progress(localized("Reading the page\u{2026}"))
        case .sent:
            progress(localized("Waiting for the model\u{2026}"))
        case .waiting(.queued):
            progress(localized("Waiting for a free request slot\u{2026}"))
        case .waiting(.rateLimited(let until)):
            progress(localized("Waiting for the provider\u{2019}s rate limit until \(AppLocale.string(from: until, date: .omitted, time: .standard))\u{2026}"))
        case .answering:
            progress(exchange.model.map { localized("Answering with \(settings.title(of: $0))\u{2026}") } ?? localized("Answering\u{2026}"))
        case .finished(let reason):
            note(PageReply.footer(for: exchange, finishedBecause: reason, settings: settings))
        case .stopped:
            // A reply stopped by closing the reader, as its first summary can be, is asked for again here.
            VStack(alignment: .leading, spacing: 6) {
                note(localized("Stopped."))
                Button(localized("Retry"), action: retry)
                    .buttonStyle(.arch(.secondary, size: .small))
            }
        case .failed(let error):
            failure(error)
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            note(text)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One sentence and one action, as the AI interface shows every error. A page that could not be read offers Retry.
    private func failure(_ error: Error) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(error is AIError ? settings.message(for: error) : error is PageConversation.PageReloaded ? localized("The page reloaded before the question went out.") : localized("Arch could not read this page."))
                .font(.system(size: 12))
                .foregroundStyle(ArchColor.error)
                .fixedSize(horizontal: false, vertical: true)
            if let action = action(for: error) {
                Button(action.title, action: action.perform)
                    .buttonStyle(.arch(.secondary, size: .small))
            }
        }
    }

    /// A cancelled request never fails: the conversation shows it as stopped. Retry would only fail again where the conversation or Settings must change: a conversation too long for the model starts over, and a question too long on its own, or for a command-line tool that gets no page data, needs another model.
    private func action(for error: Error) -> (title: String, perform: () -> Void)? {
        switch error as? AIError {
        case .contextTooLong:
            if exchange.followsEarlierQuestions, let startOver { return (localized("Start Over"), startOver) }
            return assistant.showAISettings.map { (localized("Open AI Settings"), $0) }
        case .notConfigured, .authentication, .budgetReached, .blockedByPolicy(.commandLineToolWithPageData):
            return assistant.showAISettings.map { (localized("Open AI Settings"), $0) }
        case .blockedByPolicy(.siteExcluded):
            guard let pageURL else { return nil }
            // The switch helps only while the page's own site is off; data from another address, such as a page that changed while it was read, is asked for again.
            guard !settings.allowsAI(on: pageURL) else { return (localized("Retry"), retry) }
            return (localized("Allow AI on This Site"), { [settings, retry] in
                settings.setAllowsAI(true, on: pageURL)
                retry()
            })
        default:
            return (localized("Retry"), retry)
        }
    }
}

/// Selected text a question is about, as a short quote.
struct SelectionQuote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .padding(.leading, 8)
            .overlay(alignment: .leading) { Rectangle().fill(ArchColor.quoteBar).frame(width: 2) }
    }
}

/// Shown in place of a question field on a site where AI is off. Nothing about the page is read or sent until the user allows it.
struct PageAIOffNotice: View {
    let url: URL
    @ObservedObject private var settings = AIService.shared.settings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Body text under the panel's semibold header, set apart from the note below by color alone.
            Text("AI is off for \(PageAssistant.siteName(of: url)).", bundle: .module)
                .font(.system(size: 13))
            Text("Nothing from this site goes to any provider.", bundle: .module)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Button(localized("Allow AI on This Site")) { settings.setAllowsAI(true, on: url) }
                .buttonStyle(.arch(.secondary, size: .small))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The site settings popover's Allow AI on This Site row in the This Tab group, with its switch. It shows while a feature that reads pages can run, after the engine's row, so it brings the hairline before it. What the switch allows is its help, for the pointer and VoiceOver.
struct PageAISiteRow: View {
    @ObservedObject var tab: Tab
    @ObservedObject private var service = AIService.shared
    @ObservedObject private var settings = AIService.shared.settings

    var body: some View {
        if let url = tab.url, PageAssistant.canRead(url), service.isAvailable(.pageReader) || service.isAvailable(.pageQuestion) {
            SiteSettingsDivider()
            SiteSettingsRow(symbol: "sparkles", title: localized("Allow AI on This Site"), help: localized("Features such as the page reader can send this site\u{2019}s pages to the models you chose for them.")) {
                Toggle(localized("Allow AI on This Site"), isOn: Binding(get: { settings.allowsAI(on: url) }, set: { settings.setAllowsAI($0, on: url) }))
                    .toggleStyle(.switch)
            }
        }
    }
}

/// How replies show. They render as text, never loading an image, and each link shows its full address, so a reply cannot hide where a link goes or send page data through an image's address.
enum PageReply {
    /// The reply with inline Markdown (emphasis, code, and links) and its line breaks kept. A link's address follows its text and is what opens it; an address written as it is shows once.
    static func text(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var parsed = try? AttributedString(markdown: closingStrongEmphasis(literalTildes(markdown)), options: options) else { return AttributedString(markdown) }
        // The marks that let the emphasis close leave no trace in the reply.
        while let mark = parsed.range(of: Self.emphasisMark) { parsed.removeSubrange(mark) }
        var reply = AttributedString()
        for (link, range) in parsed.runs[\.link] {
            var piece = AttributedString(parsed[range])
            let shown = String(piece.characters)
            if let link, AgentBareAddress.isBare(shown, linkingTo: link) {
                // An address written without Markdown shows once, ending before the parenthesis, punctuation, or particle that follows it.
                if link.scheme?.lowercased() != "mailto" {
                    let found = AgentBareAddress.link(in: shown)
                    let cut = piece.index(piece.startIndex, offsetByCharacters: found?.address.count ?? 0)
                    piece[..<cut].link = found?.url
                    piece[cut...].link = nil
                }
            } else if let link, shown != link.absoluteString {
                piece.link = nil
                var address = AttributedString(link.absoluteString)
                address.link = link
                piece += AttributedString(" (") + address + AttributedString(")")
            }
            reply += piece
        }
        reply.imageURL = nil
        return reply
    }

    static let emphasisMark = "\u{200B}"

    /// Every single `~` outside code spans as a literal character: models write ranges such as `3~5개` and `10:00~12:00`, which Markdown would turn into strikethrough. A pair, as in `~~struck~~`, strikes through, as GitHub's Markdown does.
    static func literalTildes(_ markdown: String) -> String {
        guard markdown.contains("~") else { return markdown }
        let pair = "\u{E000}"
        var result = ""
        for (index, part) in markdown.split(separator: "`", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result += "`" }
            result += index % 2 == 0
                ? part.replacingOccurrences(of: "~~", with: pair).replacingOccurrences(of: "~", with: "\\~").replacingOccurrences(of: pair, with: "~~")
                : String(part)
        }
        return result
    }

    /// `**` that touches punctuation on its inside, as in `**"Name"**입니다`, where CommonMark would not close the emphasis because a letter follows the closing quote and marks: a zero-width space between them lets it close, as it does in English text, where a space or punctuation follows. Code spans stay as they are.
    static func closingStrongEmphasis(_ markdown: String) -> String {
        guard markdown.contains("**") else { return markdown }
        var result = ""
        for (index, part) in markdown.split(separator: "`", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result += "`" }
            // Odd parts are inside a code span.
            guard index % 2 == 0 else { result += part; continue }
            var text = String(part)
            // An asterisk next to the marks belongs to them, as in ***bold italic***, so it is not the punctuation that needs the mark.
            text = text.replacingOccurrences(of: #"(?<=[[\p{P}\p{S}]&&[^*]])\*\*"#, with: emphasisMark + "**", options: .regularExpression)
            text = text.replacingOccurrences(of: #"\*\*(?=[[\p{P}\p{S}]&&[^*]])"#, with: "**" + emphasisMark, options: .regularExpression)
            // A code span's backtick is punctuation too, as in **`name`**로, though it ends the part: marks that touch it get the same space.
            if index > 0, text.hasPrefix("**") { text = emphasisMark + text }
            if part.endIndex != markdown.endIndex, text.hasSuffix("**") { text += emphasisMark }
            result += text
        }
        return result
    }

    /// The model that answered, its tokens, and the estimated cost when the model has a price. A provider that reports no usage, such as a command-line tool covered by the user's subscription, shows only the model.
    @MainActor static func footer(for exchange: PageConversation.Exchange, finishedBecause reason: AIFinishReason, settings: AISettingsStore) -> String {
        var parts = [exchange.model.map { localized("Answered by \(settings.title(of: $0))") } ?? localized("Answered")]
        if let usage = exchange.usage {
            parts.append(localized("\((usage.inputTokens + usage.cachedInputTokens).formatted()) input and \(usage.outputTokens.formatted()) output tokens"))
            if let model = exchange.model, let cost = settings.estimatedCost(of: usage, on: model) {
                // A single answer often costs a fraction of a cent.
                parts.append(localized("about \(cost.amount.formatted(.currency(code: cost.currency).precision(.fractionLength(2...4)).locale(AppLocale.current)))"))
            }
        }
        let footer = parts.joined(separator: " \u{00B7} ")
        return reason == .lengthLimit ? localized("\(footer). The reply reached the length limit.") : footer
    }
}
