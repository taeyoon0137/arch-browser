// The new-task composer's suggestions (docs/agents.md, The agent panel ▸ Suggestions): four tasks that suit the moment, which show at once from the attached tab's title and address and are then replaced by four the chosen model writes from the same title and address, never the page's text. A tab on a site excluded from AI or on an internal page attaches as any other and shows the page's suggestions at once, but no request goes, so its title and address reach no model, since suggestions run on their own rather than as a step the user asked for. While Arch is new to the user (`AgentSetupSuggestionWindow`), setup tasks take the general suggestions' place.
import AgentControl
import AI
import Foundation

/// Suggested tasks for a composer.
public enum AgentTaskSuggestions {
    /// How many the composer shows, each with its Command-number shortcut.
    public static let count = 4

    /// The SF Symbol for each of `immediate(for:isNewToArch:)`'s tasks, in the same order, naming what the task works on.
    static func immediateSymbols(for tab: AgentTabInfo?, isNewToArch: Bool = false) -> [String] {
        guard tab?.url != nil else {
            return isNewToArch ? ["rectangle.stack", "pin", "folder", "arrow.right.square"] : ["folder", "clock.arrow.circlepath", "newspaper", "square.on.square"]
        }
        return ["doc.text", "tablecells", "globe", "list.bullet"]
    }

    /// The symbol for a task the model wrote, whose subject the composer does not know.
    static let writtenSymbol = "sparkle"

    /// The suggestions that show at once: for the attached page, or general ones without a page, which are setup tasks while Arch is new to the user. The setup tasks say where Pinned Tabs and Favorite Tabs are, because the sidebar tools call the Persona's grid at the top favorites and each space's saved list pinned.
    public static func immediate(for tab: AgentTabInfo?, isNewToArch: Bool = false) -> [String] {
        guard let tab, let url = tab.url else {
            if isNewToArch {
                return [localized("Suggest how to organize my Spaces and Personas"),
                        localized("Tidy the Pinned Tabs at the top of my sidebar"),
                        localized("Group the Favorite Tabs in my Spaces into folders by topic"),
                        localized("Move my imported Favorite Tabs to the Spaces they fit")]
            }
            return [localized("Sort my open tabs into folders by topic"),
                    localized("Find the pages I read this week about a topic"),
                    localized("Search the web for today\u{2019}s top news and summarize it"),
                    localized("Close the tabs I have not used today")]
        }
        let site = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? localized("this site")
        return [localized("Summarize this page"),
                localized("Pull the key facts on this page into a table"),
                localized("Find more about this page\u{2019}s topic on other sites"),
                localized("List what I can do next on \(site)")]
    }

    /// The instructions for the model that writes the suggestions.
    static func instructions(language: String) -> String {
        """
        Suggest \(count) short tasks that a browser agent could do for the user right now, given only the title and address of the page the user has open. Each task is one imperative sentence of at most 60 characters, specific to the page, in the language \(language). Reply with the \(count) tasks alone, one per line, without numbers, bullets, or quotes. Do not carry out any task.
        """
    }

    /// The model's reply as tasks: its first lines, without list marks or quotes, at most `count`; nil when it gives fewer.
    static func parse(_ reply: String) -> [String]? {
        let lines = reply.split(whereSeparator: \.isNewline).map { line -> String in
            var text = line.trimmingCharacters(in: .whitespaces)
            while let first = text.first, "-*\u{2022}0123456789.)".contains(first) { text.removeFirst() }
            return text.trimmingCharacters(in: CharacterSet(charactersIn: " \"\u{201C}\u{201D}'"))
        }.filter { !$0.isEmpty && $0.count <= 120 }
        guard lines.count >= count else { return nil }
        return Array(lines.prefix(count))
    }
}

extension AgentService {
    /// Four tasks the composer's model writes for the attached page, from its title and address alone; nil when no page is attached, the page is on a site excluded from AI or an internal page, since suggestions run on their own rather than as a step the user asked for, the model gives no usable reply, or the request fails. The reply for a page address lasts the launch.
    public func suggestTasks(for tab: AgentTabInfo?, model: AIModelRef?) async -> [String]? {
        guard let tab, let url = tab.url, dependencies.suggestsTasks(url), let client = dependencies.titleClient else { return nil }
        let key = url.absoluteString
        if let kept = suggestionCache[key] { return kept }
        let language = Locale.preferredLanguages.first.flatMap { Locale.current.localizedString(forIdentifier: $0) } ?? "English"
        let address = AgentAddress.reduced(url).absoluteString
        let request = AIRequest(feature: .agent, instructions: AgentTaskSuggestions.instructions(language: language),
                                messages: [AIMessage(role: .user, parts: [.text("Title: \(tab.title)\nAddress: \(address)")])],
                                maxOutputTokens: 300, pinnedModel: model, recordsContent: false)
        var reply = ""
        do {
            for try await event in client.stream(request) {
                if case .text(let text) = event { reply += text }
            }
        } catch {
            return nil
        }
        guard let tasks = AgentTaskSuggestions.parse(reply) else { return nil }
        suggestionCache[key] = tasks
        return tasks
    }
}
