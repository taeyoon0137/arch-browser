// Configurable plugin grants require owner authentication for broad choices, retain revocations, and expire without renewal.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct PluginAgentGrantTests {
    @Test func defaultsAreNarrowAndDoNotRequestAuthentication() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        let choice = AgentPluginGrantChoice()
        #expect(choice.persona == .own && choice.spaces == .own && choice.level == .readOnly)
        #expect(choice.scopes.isEmpty && choice.approvals == .ask && choice.duration == .untilQuit)
        #expect(!choice.needsAuthentication)
        #expect(await fixture.grant(choice, service: service))
        #expect(fixture.authenticator.count == 0)
        let grant = try #require(service.pluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID))
        #expect(grant.resolvedScope(in: fixture.host) == AgentGrantScope(personaIDs: [fixture.personaID], spaceIDs: [fixture.spaceID]))
        #expect(service.fullControlPluginGrants.isEmpty)
    }

    @Test func eachBroadChoiceRequiresSuccessfulDeviceOwnerAuthentication() async throws {
        for field in 0..<3 {
            let fixture = try PluginGrantFixture()
            defer { fixture.cleanUp() }
            let service = await fixture.makeService()
            var choice = AgentPluginGrantChoice()
            if field == 0 { choice.persona = .all }
            if field == 1 { choice.approvals = .automatic }
            if field == 2 { choice.duration = .always }
            #expect(choice.needsAuthentication)
            fixture.authenticator.answer = false
            #expect(!(await fixture.grant(choice, service: service)))
            #expect(fixture.authenticator.count == 1)
            #expect(service.pluginGrantRecords.isEmpty)
            fixture.authenticator.answer = true
            #expect(await fixture.grant(choice, service: service))
            #expect(fixture.authenticator.count == 2)
            #expect(service.pluginGrantRecords.count == 1)
            #expect(service.fullControlPluginGrants.count == (field < 2 ? 1 : 0))
        }
    }

    @Test func failedAuthenticationPreservesExistingNarrowGrant() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        #expect(await fixture.grant(AgentPluginGrantChoice(), service: service))
        let previous = service.pluginGrantRecords.first
        var broad = AgentPluginGrantChoice()
        broad.approvals = .automatic
        fixture.authenticator.answer = false
        #expect(!(await fixture.grant(broad, service: service)))
        #expect(service.pluginGrantRecords.first == previous)
        #expect(service.fullControlPluginGrants.isEmpty)
    }

    @Test func revocationDuringAuthenticationCannotRestoreAccess() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        #expect(await fixture.grant(AgentPluginGrantChoice(), service: service))
        fixture.authenticator.duringAuthentication = {
            service.revokePluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID)
        }
        var choice = AgentPluginGrantChoice()
        choice.approvals = .automatic
        #expect(!(await fixture.grant(choice, service: service)))
        #expect(service.pluginGrantRecords.isEmpty)
        #expect(await fixture.call("list_spaces", service: service, accessID: UUID()).code == "notGranted")
    }

    @Test func deletedSelectionDuringAuthenticationCannotReceiveAccess() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        let space = fixture.spaceID
        fixture.authenticator.duringAuthentication = {
            fixture.host.spacesByPersona[fixture.personaID]?.removeAll { $0.id == space }
        }
        var choice = AgentPluginGrantChoice()
        choice.approvals = .automatic
        #expect(!(await service.setPluginGrant(choice, pluginID: fixture.pluginID, name: "Test Plugin", personaID: fixture.personaID, spaceID: space)))
        #expect(service.pluginGrantRecords.isEmpty)
    }

    @Test func expiredDayGrantIsNotRenewedByThePlugin() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.duration = .day
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        #expect(await fixture.call("list_spaces", service: service, accessID: accessID).status == .ok)
        fixture.now.addTimeInterval(24 * 60 * 60)
        service.expireGrants()
        #expect(service.pluginGrantRecords.isEmpty)
        #expect(await fixture.call("list_spaces", service: service, accessID: UUID()).code == "notGranted")
        #expect(service.pluginAccesses[accessID]?.isStopped == true)
    }

    @Test func onceEndsWithThePluginInstance() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.duration = .once
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        #expect(await fixture.call("list_spaces", service: service, accessID: accessID).status == .ok)
        #expect(await fixture.call("list_spaces", service: service, accessID: UUID()).code == "ended")
        service.endPluginAccess(accessID)
        #expect(service.pluginGrantRecords.isEmpty)
        #expect(await fixture.call("list_spaces", service: service, accessID: UUID()).code == "notGranted")
    }

    @Test func quitAndOnceGrantsDoNotPersistOrSilentlyRenew() async throws {
        for duration in [AgentPluginGrantChoice.Duration.once, .untilQuit] {
            let fixture = try PluginGrantFixture()
            defer { fixture.cleanUp() }
            let service = await fixture.makeService()
            var choice = AgentPluginGrantChoice()
            choice.duration = duration
            #expect(await fixture.grant(choice, service: service))
            service.stop()
            let next = await fixture.makeService()
            #expect(next.pluginGrantRecords.isEmpty)
            #expect(await fixture.call("list_spaces", service: next, accessID: UUID()).code == "notGranted")
        }
    }

    @Test func dayAndAlwaysGrantsPersistUnderTheSettingsSeal() async throws {
        for duration in [AgentPluginGrantChoice.Duration.day, .always] {
            let fixture = try PluginGrantFixture()
            defer { fixture.cleanUp() }
            let service = await fixture.makeService()
            var choice = AgentPluginGrantChoice()
            choice.duration = duration
            choice.scopes = AgentGrantScopes(searchHistory: true, startTasks: true, watchEvents: true)
            #expect(await fixture.grant(choice, service: service))
            let previous = try #require(service.pluginGrantRecords.first)
            service.stop()
            let next = await fixture.makeService()
            #expect(next.state == .ready)
            #expect(next.pluginGrantRecords == [previous])
            #expect(await fixture.call("list_spaces", service: next, accessID: UUID()).status == .ok)
        }
    }

    @Test func revocationPersistsAndEndsActiveInstances() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.duration = .always
        choice.approvals = .automatic
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        _ = await fixture.call("list_spaces", service: service, accessID: accessID)
        service.revokePluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID)
        #expect(service.pluginAccesses[accessID]?.isStopped == true)
        #expect(service.fullControlPluginGrants.isEmpty)
        #expect(await fixture.call("list_spaces", service: service, accessID: UUID()).code == "notGranted")
        service.stop()
        let next = await fixture.makeService()
        #expect(next.pluginGrantRecords.isEmpty)
        #expect(await fixture.call("list_spaces", service: next, accessID: UUID()).code == "notGranted")
    }

    @Test func editingGrantReplacesLiveAuthorityForTheSameInstance() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        let accessID = UUID()
        #expect(await fixture.call("list_spaces", service: service, accessID: accessID).status == .ok)
        let previous = try #require(service.pluginAccesses[accessID])
        var choice = AgentPluginGrantChoice()
        choice.spaces = .all
        #expect(await fixture.grant(choice, service: service))
        #expect(previous.isStopped)
        #expect(await fixture.call("list_spaces", service: service, accessID: accessID).status == .ok)
        #expect(service.pluginAccesses[accessID]?.record.id != previous.record.id)
    }

    @Test func grantsAreSeparateForTheSamePluginInDifferentPersonas() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        #expect(await fixture.grant(AgentPluginGrantChoice(), service: service))
        let other = fixture.host.personas[1].id
        #expect(service.pluginGrant(pluginID: fixture.pluginID, personaID: other) == nil)
        #expect(await service.setPluginGrant(AgentPluginGrantChoice(), pluginID: fixture.pluginID, name: "Other", personaID: other, spaceID: fixture.host.spaces(in: other)[0].id))
        service.revokePluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID)
        #expect(service.pluginGrant(pluginID: fixture.pluginID, personaID: other) != nil)
    }

    @Test func legacySettingsDecodeWithNoPluginAuthority() throws {
        let settings = try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8))
        #expect(settings.pluginGrants.isEmpty && settings.configuredPluginGrants.isEmpty)
    }
}
