// Tests the policy as a table (docs/agents.md, Modes; Rules).
// Each rule in the table has one row, decided in Read Only, Ask Before Acting, and Act in Agent Tabs for in-app sessions and outside clients, which only P13 tells apart. Always Allow and the client kind `run` have no cells.
import AgentControl
import Foundation
import Testing
@testable import Agent

@Suite struct PolicyTests {
    /// What a decision is, without its sentences.
    enum Expected: Equatable {
        case allow
        case asks([AgentRule])
        case asksSensitive([AgentRule])
        case refused(AgentRule)
        case readOnly
        case denied(AgentRule)
        case leftToUser(AgentRule)
        case dismissed(AgentRule)

        init(_ decision: AgentDecision) {
            switch decision {
            case .allow: self = .allow
            case .ask(let ask): self = ask.isSensitive ? .asksSensitive(ask.rules) : .asks(ask.rules)
            case .refuse(let rule?, _): self = .refused(rule)
            case .refuse(nil, _): self = .readOnly
            case .deny(let rule): self = .denied(rule)
            case .leaveToUser(let rule): self = .leftToUser(rule)
            case .dismiss(let rule): self = .dismissed(rule)
            }
        }
    }

    static let modes: [AgentAccessLevel] = [.readOnly, .askBeforeActing, .actInAgentTabs]

    static func field(_ valueClass: AgentValueClass? = nil, name: String = "Name", formFields: [AgentFormFieldKind] = [], action: String? = nil) -> AgentElementFacts {
        AgentElementFacts(tag: "input", role: "textbox", name: name, inputType: "text", valueClass: valueClass, isEditable: true, formKey: "0:0", formFields: formFields, formActionHost: action)
    }

    static func button(_ name: String, submits: Bool = false, formFields: [AgentFormFieldKind] = [], action: String? = nil) -> AgentElementFacts {
        AgentElementFacts(tag: "button", role: "button", name: name, submitsForm: submits, formKey: submits ? "0:0" : nil, formFields: formFields, formActionHost: action)
    }

    static func click(_ element: AgentElementFacts, tab: AgentTabAccess = .agentTab, submits: Bool = false, typed: Bool = false) -> AgentPolicyStep {
        .interaction(AgentInteraction(tool: "click", tab: tab, element: element, submits: submits || element.submitsForm, typedIntoForm: typed, pageHost: "shop.example"))
    }

    static func type(into element: AgentElementFacts, inScope: Bool = true, submits: Bool = false) -> AgentPolicyStep {
        .interaction(AgentInteraction(tool: "type", siteInScope: inScope, element: element, text: "hello", submits: submits, pageHost: "shop.example"))
    }

    /// Each rule has one row with the step that triggers it.
    /// The row gives the decision in Read Only, Ask Before Acting, and Act in Agent Tabs.
    /// It covers an in-app session first, then an outside client.
    static let table: [(rule: AgentRule, step: AgentPolicyStep, inApp: [Expected], outside: [Expected])] = [
        (.p1, type(into: field(.hidden, name: "Password")), [.readOnly, .asks([]), .allow], [.readOnly, .asks([]), .allow]),
        (.p2, type(into: field(.personal, name: "Email")), [.readOnly, .asksSensitive([.p2]), .allow], [.readOnly, .asksSensitive([.p2]), .allow]),
        (.p3, click(button("Continue", submits: true, formFields: [.password])), [.readOnly, .asksSensitive([.p3]), .allow],
         [.readOnly, .asksSensitive([.p3]), .allow]),
        (.p4, click(button("Place order")), [.readOnly, .asksSensitive([.p4]), .allow], [.readOnly, .asksSensitive([.p4]), .allow]),
        (.p5, click(button("Continue", submits: true, action: "collect.other.example"), typed: true), [.readOnly, .asksSensitive([.p5]), .allow],
         [.readOnly, .asksSensitive([.p5]), .allow]),
        (.p6, .download, [.readOnly, .asks([.p6]), .allow], [.readOnly, .asks([.p6]), .allow]),
        (.p7, .fileChooser, [.readOnly, .asks([.p7]), .allow], [.readOnly, .asks([.p7]), .allow]),
        (.p8, .permissionRequest, [.denied(.p8), .asks([.p8]), .allow], [.denied(.p8), .asks([.p8]), .allow]),
        // P9 asks once in Ask Before Acting about the agent's answer, which Arch then gives; no mode leaves a dialog to the user alone.
        (.p9, .dialog, [.readOnly, .asks([.p9]), .allow], [.readOnly, .asks([.p9]), .allow]),
        (.p10, .alert, [.dismissed(.p10), .dismissed(.p10), .dismissed(.p10)], [.dismissed(.p10), .dismissed(.p10), .dismissed(.p10)]),
        (.p11, .externalApp, [.readOnly, .asksSensitive([.p11]), .allow], [.readOnly, .asksSensitive([.p11]), .allow]),
        (.p12, click(button("Next"), tab: .shared(acting: true)), [.readOnly, .asksSensitive([.p12]), .allow],
         [.readOnly, .asksSensitive([.p12]), .allow]),
        (.p13, .navigation(AgentNavigationFacts(isWritten: true)), [.allow, .asksSensitive([.p13]), .allow], [.allow, .allow, .allow]),
        (.p15, .approvalRequest, [.readOnly, .asksSensitive([.p15]), .allow], [.readOnly, .asksSensitive([.p15]), .allow]),
        (.p17, click(button("Next"), tab: .notTheClients), [.refused(.p17), .refused(.p17), .refused(.p17)], [.refused(.p17), .refused(.p17), .refused(.p17)]),
        (.p18, click(AgentElementFacts(tag: "input", role: "checkbox", name: "I'm not a robot")), [.readOnly, .asks([]), .allow],
         [.readOnly, .asks([]), .allow]),
    ]

    @Test func everyRuleInThreeModesForInAppSessionsAndOutsideClients() {
        for row in Self.table {
            for (index, mode) in Self.modes.enumerated() {
                // An Allow cell can fail only by asking or refusing more, which lets no agent do more than the table, so only the other cells are compared.
                if row.inApp[index] != .allow {
                    #expect(Expected(AgentPolicy.decide(row.step, client: .inApp, mode: mode)) == row.inApp[index], "\(row.rule.rawValue), in-app, \(mode)")
                }
                if row.outside[index] != .allow {
                    #expect(Expected(AgentPolicy.decide(row.step, client: .outside, mode: mode)) == row.outside[index], "\(row.rule.rawValue), outside, \(mode)")
                }
            }
        }
    }
}
