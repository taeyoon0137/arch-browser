// The task field offers live user tabs and keeps the document the user chose until submission.
import Foundation

@MainActor extension AgentService {
    func mentionCandidates(for draft: AgentComposerContext, excluding tabIDs: Set<UUID> = []) -> [AgentTabInfo] {
        // The legacy Agents Persona start deliberately drops attachments from the source Persona.
        guard !draft.usesAgentsPersona else { return [] }
        let tabs: [AgentTabInfo]
        if let privateID = draft.privateSessionID {
            guard host.hasPrivateSession(privateID) else { return [] }
            tabs = host.userTabs(in: privateID)
        } else {
            guard host.spaces(in: draft.personaID).contains(where: { $0.id == draft.spaceID }) else { return [] }
            let range = draft.tabRange ?? settings.newSessionTabRange
            let personas = range == .allPersonas ? host.personas.map(\.id) : [draft.personaID]
            tabs = personas.flatMap { host.userTabs(in: $0) }.filter { range != .space || $0.spaceID == draft.spaceID }
        }
        return orderedMentionCandidates(tabs, currentTabID: draft.tab?.id, excluding: tabIDs)
    }

    func mentionCandidates(for session: AgentSession, currentTabID: UUID? = nil, excluding tabIDs: Set<UUID> = []) -> [AgentTabInfo] {
        guard canEditAttachments(of: session), session.privateSessionID.map(host.hasPrivateSession) ?? true else { return [] }
        return orderedMentionCandidates(userTabsInRange(of: session), currentTabID: currentTabID, excluding: tabIDs)
    }

    /// A changed document, closed tab, or changed scope invalidates the entire selection.
    func reviewedMentions(_ choices: [AgentTabInfo], for draft: AgentComposerContext) -> [AgentTabInfo]? {
        reviewedMentions(choices, among: mentionCandidates(for: draft))
    }

    /// Validate every document before granting any tab, then use the panel's existing sharing path.
    @discardableResult func shareMentions(_ choices: [AgentTabInfo], with session: AgentSession) -> Bool {
        guard canEditAttachments(of: session), session.privateSessionID.map(host.hasPrivateSession) ?? true,
              let current = reviewedMentions(choices, among: userTabsInRange(of: session).filter { $0.canShareWithAgent(allowsAI: dependencies.allowsAI) }) else { return false }
        for tab in current where !session.handles.sharedTabIDs.contains(tab.id) {
            guard share(tab, with: session) else { return false }
        }
        return true
    }

    private func orderedMentionCandidates(_ tabs: [AgentTabInfo], currentTabID: UUID?, excluding tabIDs: Set<UUID>) -> [AgentTabInfo] {
        var seen = tabIDs
        var result = tabs.filter { $0.canShareWithAgent(allowsAI: dependencies.allowsAI) && seen.insert($0.id).inserted }
        if let index = result.firstIndex(where: { $0.id == currentTabID }), index != 0 {
            result.insert(result.remove(at: index), at: 0)
        }
        return result
    }

    private func reviewedMentions(_ choices: [AgentTabInfo], among candidates: [AgentTabInfo]) -> [AgentTabInfo]? {
        var seen: Set<UUID> = []
        var result: [AgentTabInfo] = []
        for choice in choices {
            guard let current = candidates.first(where: { $0.showsSameDocument(as: choice) }) else { return nil }
            if seen.insert(current.id).inserted { result.append(current) }
        }
        return result
    }
}
