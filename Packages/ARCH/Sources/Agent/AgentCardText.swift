// The sentence a card leads with, in the language Arch runs in (docs/agent-panel-design.md, As built). The host keeps its English sentence (`AgentApproval.action`) for task events and logs; the card, the Touch ID prompt, and the agent folder's row show this one.
import AgentControl
import ARCHEngine
import Foundation

@MainActor enum AgentCardText {
    /// The longest tab title a sentence quotes before it is cut with an ellipsis.
    static let titleLimit = 60

    /// A tab's title in quotes, cut at `titleLimit` characters, or nil when it has none. Sentences the user reads name a tab by it, never by the handle agents use.
    static func tabTitle(_ tab: AgentTabInfo?) -> String? { tab.flatMap { quotedTitle($0.title) } }

    /// A title in quotes, cut at `titleLimit` characters, or nil when it is empty.
    static func quotedTitle(_ title: String) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let cut = title.count > titleLimit ? String(title.prefix(titleLimit - 1)) + "\u{2026}" : title
        return "\u{201C}\(AgentToolHost.quoted(cut))\u{201D}"
    }

    /// A tab as a card's detail names it (`AgentCardDetail`): its title on one line, without the quotes a sentence needs, or its site when it has no title.
    static func rowName(title: String, url: URL?) -> String? {
        let title = AgentToolHost.oneLine(title).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? site(of: url) : title
    }

    static func rowName(_ tab: AgentTabInfo?) -> String? { tab.flatMap { rowName(title: $0.title, url: $0.url) } }

    /// A tab as a sentence names it: its title in quotes, or its host when it has no title; nil when it has neither.
    static func tabName(_ tab: AgentTabInfo?) -> String? {
        tabTitle(tab) ?? site(of: tab?.url)
    }

    /// Whether the address is a page of an extension, which has only the extension's identifier where a site has its host.
    static func isExtensionPage(_ url: URL?) -> Bool { url?.scheme?.lowercased().hasSuffix("-extension") == true }

    /// A page's site as sentences name it; nil for an extension's page.
    static func site(of url: URL?) -> String? { isExtensionPage(url) ? nil : url.flatMap(AgentActivityEntry.site(of:)) }

    /// Where a step happens: the page's site, or an extension's page by its title.
    static func place(of tab: AgentTabInfo) -> String? { isExtensionPage(tab.url) ? tabTitle(tab) : site(of: tab.url) }

    /// A card's sentence with each mention of the tab's handle, such as `t3`, replaced by the tab's name; unchanged when the tab has no name. A mention is the handle on its own: a Korean particle may follow it, but not a letter or digit of a longer word or a file name's extension, and quoted page text such as a file name keeps it.
    static func naming(_ text: String, handle: String?, tab: AgentTabInfo?) -> String {
        guard let handle, !handle.isEmpty, let name = tabName(tab),
              let pattern = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_.\u{201C}])" + NSRegularExpression.escapedPattern(for: handle) + "(?![A-Za-z0-9_\u{201D}]|\\.[A-Za-z0-9])") else { return text }
        return pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: name))
    }

    /// A sentence of the policy's, which agents read in English, in the language Arch runs in; the English sentence while the catalog has no translation of its current wording.
    static func policy(_ sentence: String) -> String {
        localized(String.LocalizationValue(sentence))
    }

    /// A call of a tool on one of the user's own MCP servers.
    static func toolServerCall(name: String, server: String) -> String {
        localized("Use \(name) on \(server)")
    }

    /// An element as the card names it: its name in quotes whose closing quote inside is doubled, its role, or the page.
    static func element(_ facts: AgentElementFacts?) -> String {
        guard let facts else { return localized("the page") }
        if facts.name.isEmpty {
            switch facts.role.lowercased() {
            case "button": return localized("button")
            case "link", "a": return localized("link")
            case "textbox", "textarea": return localized("text field")
            case "checkbox": return localized("checkbox")
            case "combobox", "select": return localized("menu")
            default: return localized("control")
            }
        }
        return "\u{201C}\(AgentToolHost.quoted(facts.name))\u{201D}"
    }

    /// A page step: click, type, press, select, scroll, or hover, with its site and whether it submits the form.
    static func action(_ tool: String, arguments: [String: AgentJSON], facts: AgentElementFacts?, site: String?, submits: Bool) -> String {
        let element = element(facts)
        let base: String
        switch (tool, site) {
        case ("click", let site?): base = localized("Click \(element) on \(site)")
        case ("click", nil): base = localized("Click \(element)")
        case ("fill_input", let site?): base = localized("Fill \(element) on \(site) with protected input")
        case ("fill_input", nil): base = localized("Fill \(element) with protected input")
        case ("type", let site?): base = localized("Type into \(element) on \(site)")
        case ("type", nil): base = localized("Type into \(element)")
        case ("press", let site?):
            base = localized("Press \("\u{201C}\(AgentToolHost.quoted(arguments["keys"]?.stringValue ?? ""))\u{201D}") in \(element) on \(site)")
        case ("press", nil): base = localized("Press \("\u{201C}\(AgentToolHost.quoted(arguments["keys"]?.stringValue ?? ""))\u{201D}") in \(element)")
        case ("select_option", _):
            let values = (AgentToolHost.strings(arguments["values"]) ?? []).map { "\u{201C}\(AgentToolHost.quoted($0))\u{201D}" }.joined(separator: ", ")
            base = site.map { localized("Choose \(values) in \(element) on \($0)") } ?? localized("Choose \(values) in \(element)")
        case ("scroll", _) where facts == nil: base = site.map { localized("Scroll on \($0)") } ?? localized("Scroll")
        case ("scroll", _): base = site.map { localized("Scroll to \(element) on \($0)") } ?? localized("Scroll to \(element)")
        case ("drag", _): base = site.map { localized("Drag \(element) on \($0)") } ?? localized("Drag \(element)")
        default: base = site.map { localized("Hover over \(element) on \($0)") } ?? localized("Hover over \(element)")
        }
        return submits ? localized("\(base), then submit the form") : base
    }

    /// A P13 card: an address, or a redirect hop off the scope, in a tab or a new agent tab.
    static func address(handle: String?, isHop: Bool) -> String {
        switch (handle, isHop) {
        case (let handle?, false): return localized("Open an address in \(handle)")
        case (nil, false): return localized("Open an address in a new agent tab")
        case (let handle?, true): return localized("Follow a redirect in \(handle) to a site outside the session\u{2019}s scope")
        case (nil, true): return localized("Follow a redirect in a new agent tab to a site outside the session\u{2019}s scope")
        }
    }

    /// `request_approval`'s card, by the kind of step.
    static func requested(_ kind: String, host: String?) -> String {
        let what: String
        switch kind {
        case "submit": what = localized("submit a form")
        case "purchase": what = localized("make a purchase")
        case "send": what = localized("send a message")
        case "delete": what = localized("delete something")
        case "download": what = localized("download a file")
        default: what = localized("take a step")
        }
        return host.map { localized("Approve the agent\u{2019}s request to \(what) on \($0)") } ?? localized("Approve the agent\u{2019}s request to \(what)")
    }

    /// `hand_to_user`'s card.
    static func handedTab(_ handle: String, site: String?, reason: String) -> String {
        let needs: String
        switch reason {
        case "sign_in": needs = localized("sign in")
        case "verification": needs = localized("enter a verification code")
        case "payment": needs = localized("enter payment details")
        default: needs = localized("take a step")
        }
        return site.map { localized("The agent hands you \(handle) on \($0) to \(needs)") } ?? localized("The agent hands you \(handle) to \(needs)")
    }

    /// The headline of `hand_to_user`'s card in the agent panel: what the user does in the page the card shows, or, while the page shows elsewhere, in the tab the card names on its own line.
    static func handOffHeadline(_ reason: String, showsPage: Bool) -> String {
        switch (reason, showsPage) {
        case ("sign_in", true): localized("Sign in on this page")
        case ("verification", true): localized("Enter the verification code on this page")
        case ("payment", true): localized("Enter payment details on this page")
        case (_, true): localized("Finish the step on this page")
        case ("sign_in", false): localized("Sign in in the handed tab")
        case ("verification", false): localized("Enter the verification code in the handed tab")
        case ("payment", false): localized("Enter payment details in the handed tab")
        default: localized("Finish the step in the handed tab")
        }
    }

    /// P19's card for a tab the user shared.
    static func rename(_ named: String, clears: Bool, site: String?) -> String {
        switch (clears, site) {
        case (false, let site?): return localized("Rename your tab \(named) on \(site)")
        case (false, nil): return localized("Rename your tab \(named)")
        case (true, let site?): return localized("Clear the suggested name of your tab \(named) on \(site)")
        case (true, nil): return localized("Clear the suggested name of your tab \(named)")
        }
    }

    /// P6's card.
    static func download(_ name: String, site: String?, handle: String) -> String {
        let quoted = "\u{201C}\(AgentToolHost.quoted(name))\u{201D}"
        return site.map { localized("Download \(quoted) from \($0) in \(handle)") } ?? localized("Download \(quoted) in \(handle)")
    }

    /// P9's card about the agent's answer to a page question (`answer_dialog`).
    static func dialogAnswer(_ dialog: AgentWaitingDialog, _ answer: AgentDialogAnswer, handle: String) -> String {
        let choice = (answer.choice ?? (dialog.choices.count == 1 ? 0 : nil)).flatMap {
            dialog.choices.indices.contains($0) ? "\u{201C}\(AgentToolHost.quoted(AgentToolHost.oneLine(dialog.choices[$0])))\u{201D}" : nil
        }
        switch dialog.kind {
        case .confirm: return answer.accepts ? localized("In \(handle), answer the confirm dialog with OK") : localized("In \(handle), answer the confirm dialog with Cancel")
        case .prompt:
            guard answer.accepts else { return localized("In \(handle), answer the prompt dialog with Cancel") }
            guard let text = answer.text else { return localized("In \(handle), answer the prompt dialog with its default text") }
            return localized("In \(handle), answer the prompt dialog with \("\u{201C}\(AgentToolHost.quoted(AgentToolHost.oneLine(text)))\u{201D}")")
        case .leavePage: return answer.accepts ? localized("In \(handle), leave the page") : localized("In \(handle), stay on the page")
        case .passkey:
            guard answer.accepts else { return localized("In \(handle), cancel the passkey request") }
            return choice.map { localized("In \(handle), use \($0) for the passkey request") } ?? localized("In \(handle), continue the passkey request in Chromium")
        case .federatedSignIn:
            guard answer.accepts else { return localized("In \(handle), cancel the sign-in request") }
            return choice.map { localized("In \(handle), sign in with \($0)") } ?? localized("In \(handle), open the provider\u{2019}s sign-in page")
        case .signIn, .signInForAgent: return localized("In \(handle), cancel the sign-in")
        }
    }

    /// P9's card about the agent's answer to an HTTP sign-in (`answer_sign_in`), which names the user name, never the password.
    static func signIn(user: String, site: String?, handle: String) -> String {
        let quoted = "\u{201C}\(AgentToolHost.quoted(AgentToolHost.oneLine(user)))\u{201D}"
        return site.map { localized("Sign in as \(quoted) to \($0) in \(handle)") } ?? localized("Sign in as \(quoted) in \(handle)")
    }

    /// P11's card.
    static func externalApp(_ app: String, handle: String, site: String?) -> String {
        site.map { localized("Open a link in \(app) from \(handle) on \($0)") } ?? localized("Open a link in \(app) from \(handle)")
    }

    /// P7's card.
    /// A P7 card's note under its title: the types the page accepts, the folder, or the name it suggests, and what the answers do.
    static func chooserNote(_ request: EngineFileChooserRequest, listing listed: Int, suggestedName: String?) -> String {
        var sentences: [String] = []
        switch request.mode {
        case .openFile, .openFiles:
            let types = request.acceptedTypes
            if !types.isEmpty, request.allowedContentTypes != nil {
                let list = types.prefix(listed).joined(separator: ", ")
                let more = types.count - listed
                sentences.append(more > 0 ? localized("The page accepts \(list) and \(more) more.") : localized("The page accepts \(list)."))
            }
        case .openFolder: sentences.append(localized("The page receives every file in the folder."))
        case .save:
            if let suggestedName { sentences.append(localized("The page suggests the name \("\u{201C}\(suggestedName)\u{201D}").")) }
        }
        sentences.append(localized("Allow Once gives the page the files above, and Deny gives it none."))
        return sentences.joined(separator: " ")
    }

    static func chooser(_ mode: EngineFileChooserRequest.Mode, asker: String, handle: String) -> String {
        let what: String
        switch mode {
        case .openFile: what = localized("Choose a file for \(asker)")
        case .openFiles: what = localized("Choose files for \(asker)")
        case .openFolder: what = localized("Choose a folder for \(asker)")
        case .save: what = localized("Choose where \(asker) saves a file")
        }
        return "\(what) (\(handle))"
    }

    /// The sidebar's card for an outside client.
    static func sidebar(readOnly: Bool, spaces: [String]) -> String {
        let place = spaces.isEmpty ? localized("your spaces") : spaces.joined(separator: ", ")
        return readOnly ? localized("See the tabs, folders, and pinned tabs of your sidebar in \(place)") : localized("See and organize your tabs, folders, spaces, and pinned tabs in \(place)")
    }
}

/// The details that an icon names, so that a card shows several of them on one line.
@MainActor extension AgentCardDetail {
    static func tab(_ tab: AgentTabInfo?) -> AgentCardDetail? {
        tab.flatMap { .tab(title: $0.title, url: $0.url, id: $0.id) }
    }

    /// A page by its title or site, with the icon of the open tab that has it.
    static func tab(title: String, url: URL?, id: UUID? = nil) -> AgentCardDetail? {
        AgentCardDetail(localized("Tab"), AgentCardText.rowName(title: title, url: url), icon: .tab(id))
    }

    static func space(_ name: String?) -> AgentCardDetail? { AgentCardDetail(localized("Space"), name, icon: .symbol("square.on.square")) }

    static func window(_ name: String?) -> AgentCardDetail? { AgentCardDetail(localized("Window"), name, icon: .symbol("macwindow")) }

    static func folder(_ name: String?) -> AgentCardDetail? { AgentCardDetail(localized("Folder"), name, icon: .symbol("folder")) }

    static func site(_ host: String?) -> AgentCardDetail? { AgentCardDetail(localized("Site"), host, icon: .symbol("globe")) }

    static func engine(_ engine: EngineKind) -> AgentCardDetail? {
        AgentCardDetail(localized("Engine"), engine == .webKit ? "WebKit" : "Chromium", icon: .engine(engine))
    }

    /// Where the step puts what the card names before it.
    static func destination(_ place: String?) -> AgentCardDetail? { AgentCardDetail(localized("Move To"), place, icon: .symbol("arrow.right")) }

    /// What the step sets.
    static func newValue(_ value: String?) -> AgentCardDetail? { AgentCardDetail(localized("New Value"), value, icon: .symbol("arrow.right")) }
}
