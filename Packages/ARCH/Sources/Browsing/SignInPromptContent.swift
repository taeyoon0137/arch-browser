// The card of each step of a page's federated sign-in request (FedCM) on the Chromium engine, in which a site asks the user to sign in with an account of an identity provider, and what each answer means for the engine. The site's and the provider's names and the accounts' names come from the engine; the rest is Arch's words.
import AppKit
import ARCHEngine

extension TabPromptContent {
    /// The card of a sign-in step, under the page's identity. A request that the page started by itself, without the user's click, shows without dimming or holding its page, so the page goes on working while the card offers the accounts.
    static func signIn(_ step: EngineSignInStep, identity: PromptIdentity) -> PromptContent {
        let site = step.relyingParty
        let provider = step.providers.count == 1 ? step.providers[0] : nil
        let cancel = PromptButton(id: "cancel", title: localized("Cancel"))
        var content = PromptContent(kind: .federatedSignIn, identity: identity, buttons: [cancel], cancelButtonID: "cancel")
        content.blocksPage = step.isActiveMode
        content.glyph = glyph(for: provider)
        switch step.kind {
        case .accounts:
            content.title = provider.map { contextTitle(step.context, site: site, provider: $0.name) } ?? localized("Choose an account for \(site)")
            content.choices = accountChoices(of: step)
            if step.accounts.contains(where: { !$0.isReturning }) {
                let sharer = provider?.name ?? localized("The account\u{2019}s provider")
                content.notes = [PromptNote(id: "disclosure", symbol: "info.circle",
                                            text: localized("If you continue with an account that hasn\u{2019}t signed in here before, \(sharer) shares its name, email address, and profile picture with \(site)."),
                                            tone: .info)]
            }
        case .loading:
            content.title = provider.map { contextTitle(step.context, site: site, provider: $0.name) } ?? localized("Signing in to \(site)")
            content.message = localized("Waiting for the account\u{2019}s provider.")
        case .verifying:
            // The request signs in by itself, so the card only says so, and Close only hides it.
            let account = step.accounts.first
            content.title = localized("Signing in to \(site)")
            content.message = account.map { localized("Signing in as \(accountTitle($0)).") }
            content.buttons = [PromptButton(id: "cancel", title: localized("Close"))]
        case .signedOut:
            let name = provider?.name ?? localized("the account\u{2019}s provider")
            content.title = localized("You\u{2019}re signed out of \(name)")
            content.message = localized("Sign in to \(name) to continue to \(site).")
            if provider?.canSignIn == true {
                content.buttons = [cancel, PromptButton(id: "signIn", title: localized("Continue"))]
                content.defaultButtonID = "signIn"
            }
        case .error:
            let name = provider?.name ?? localized("the account\u{2019}s provider")
            content.glyph = .symbol("exclamationmark.triangle.fill", tint: .caution, label: localized("Sign In"))
            content.title = localized("Couldn\u{2019}t sign in to \(site) with \(name)")
            content.message = errorMessage(step.errorCode)
            let close = PromptButton(id: "cancel", title: localized("Close"))
            if step.hasErrorDetails {
                content.buttons = [PromptButton(id: "details", title: localized("More Details"), isAlternative: true), close]
            } else {
                content.buttons = [close]
            }
            content.defaultButtonID = "cancel"
        }
        return content
    }

    /// A choice picks its account, a provider row or Continue signs in to that provider, More Details opens the provider's page about the error, and Cancel or Close closes the step for the user. A card that ended without the user, as when its tab closed, dismisses the step, which does not hold the site back.
    static func signInAnswer(_ response: PromptResponse) -> EngineSignInAnswer {
        guard case let .answered(answer) = response else { return .dismiss }
        if answer.buttonID.hasPrefix(accountPrefix), let index = Int(answer.buttonID.dropFirst(accountPrefix.count)) { return .selectAccount(index) }
        if answer.buttonID.hasPrefix(providerPrefix), let index = Int(answer.buttonID.dropFirst(providerPrefix.count)) { return .signIn(provider: index) }
        switch answer.buttonID {
        case "signIn": return .signIn(provider: 0)
        case "details": return .showErrorDetails
        default: return .cancel
        }
    }

    private static let accountPrefix = "account-"
    private static let providerPrefix = "provider-"

    private static func glyph(for provider: EngineSignInStep.Provider?) -> PromptGlyph {
        if let provider, let icon = provider.icon { return .appIcon(icon, label: provider.name) }
        return .symbol("person.crop.circle.badge.checkmark", tint: .accent, label: localized("Sign In"))
    }

    private static func contextTitle(_ context: EngineSignInStep.Context, site: String, provider: String) -> String {
        switch context {
        case .signIn: localized("Sign in to \(site) with \(provider)")
        case .signUp: localized("Sign up for \(site) with \(provider)")
        case .use: localized("Use \(site) with \(provider)")
        case .continue: localized("Continue to \(site) with \(provider)")
        }
    }

    private static func accountTitle(_ account: EngineSignInStep.Account) -> String {
        account.name.isEmpty ? account.identifier : account.name
    }

    /// Each account with its picture, then a row for each provider the user may sign in to: another account of a provider that lists accounts, or the provider itself.
    private static func accountChoices(of step: EngineSignInStep) -> [PromptChoice] {
        let accounts = step.accounts.enumerated().map { index, account in
            let identifier = account.name.isEmpty || account.identifier == account.name ? nil : account.identifier
            let provider = step.providers.count > 1 && step.providers.indices.contains(account.provider) ? step.providers[account.provider].name : nil
            let detail = [identifier, provider].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
            return PromptChoice(id: "\(accountPrefix)\(index)", symbol: "person.crop.circle", title: accountTitle(account), detail: detail.isEmpty ? nil : detail,
                                image: account.picture)
        }
        let providers = step.providers.enumerated().compactMap { index, provider -> PromptChoice? in
            guard provider.canSignIn else { return nil }
            let hasAccounts = step.accounts.contains { $0.provider == index }
            let title = hasAccounts
                ? (step.providers.count > 1 ? localized("Use another \(provider.name) account") : localized("Use another account"))
                : localized("Continue with \(provider.name)")
            return PromptChoice(id: "\(providerPrefix)\(index)", symbol: "person.crop.circle.badge.plus", title: title)
        }
        return accounts + providers
    }

    /// The identity provider's error code in Arch's words; codes the standard does not name get general words.
    private static func errorMessage(_ code: String) -> String {
        switch code {
        case "invalid_request": localized("The site\u{2019}s request isn\u{2019}t one the provider accepts.")
        case "unauthorized_client": localized("The site isn\u{2019}t allowed to use this account\u{2019}s provider.")
        case "access_denied": localized("The account\u{2019}s provider refused access.")
        case "temporarily_unavailable": localized("The account\u{2019}s provider is busy. Try again later.")
        case "server_error": localized("The account\u{2019}s provider had a problem. Try again later.")
        default: localized("Try again from the page.")
        }
    }
}
