// The requests to Settings ▸ Extensions that wait for one another, as the store sheets for the extensions a browser import brings: each becomes pending as the one before it is answered, in order, with no request twice, the request a list answers marked before the next becomes pending, Skip Remaining, and requests of gone Personas dropped.
import Browsing
import Combine
import Foundation
@testable import Preferences
import Testing

@MainActor @Suite struct PluginsRequestsTests {
    private func store(_ id: String) -> PluginsRequest {
        PluginsRequest(persona: Persona.defaultID, space: nil, action: .installFromWebStore(id))
    }

    @Test func queuedRequestsBecomePendingOneAfterAnother() {
        let requests = PluginsRequests()
        requests.enqueue([store("a"), store("b")])
        #expect(requests.pending == store("a"))
        // A later batch waits behind the first.
        requests.enqueue([store("c")])
        #expect(requests.pending == store("a"))
        var answered: [PluginsRequest] = []
        while let pending = requests.pending {
            answered.append(pending)
            requests.takeNext()
        }
        #expect(answered == [store("a"), store("b"), store("c")])
        requests.enqueue([])
        #expect(requests.pending == nil)
    }

    @Test func aSingleRequestPutsTheDisplacedOneBackInFront() {
        let requests = PluginsRequests()
        requests.enqueue([store("a"), store("b")])
        requests.request(store("single"))
        var answered: [PluginsRequest] = []
        while let pending = requests.pending {
            answered.append(pending)
            requests.takeNext()
        }
        #expect(answered == [store("single"), store("a"), store("b")])
    }

    @Test func requestsForAGonePersonaAreDropped() {
        let requests = PluginsRequests()
        let other = UUID()
        requests.enqueue([PluginsRequest(persona: other, space: nil, action: .installFromWebStore("a")), store("b"),
                          PluginsRequest(persona: other, space: nil, action: .installFromWebStore("c")), store("d")])
        requests.dropRequests(keeping: [Persona.defaultID])
        var answered: [PluginsRequest] = []
        while let pending = requests.pending {
            answered.append(pending)
            requests.takeNext()
        }
        #expect(answered == [store("b"), store("d")])
    }

    @Test func theAnsweredRequestIsMarkedBeforeTheNextBecomesPending() {
        let requests = PluginsRequests()
        let other = PluginsRequest(persona: UUID(), space: nil, action: .installFromWebStore("b"))
        requests.enqueue([store("a"), other])
        // The section reads `answering` as `pending` changes, to keep the list whose sheet just opened.
        var answeringAtChange: [PluginsRequest?] = []
        let subscription = requests.$pending.dropFirst().sink { _ in answeringAtChange.append(requests.answering) }
        requests.beginAnswering(store("a"))
        #expect(requests.pending == other)
        #expect(answeringAtChange == [store("a")])
        #expect(requests.answeringIsQueued)
        requests.endAnswering()
        #expect(requests.answering == nil)
        subscription.cancel()
    }

    @Test func aRequestIsNotAskedTwice() {
        let requests = PluginsRequests()
        requests.enqueue([store("a"), store("b"), store("a")])
        #expect(requests.queued == [store("b")])
        requests.beginAnswering(store("a"))
        // The one shown, the one pending, and one waiting are each asked once.
        requests.request(store("a"))
        requests.request(store("b"))
        requests.enqueue([store("b"), store("c"), store("c")])
        requests.request(store("c"))
        #expect(requests.pending == store("c"))
        #expect(requests.queued == [store("b")])
        requests.beginAnswering(store("c"))
        #expect(!requests.answeringIsQueued)
    }

    @Test func skipRemainingDropsTheWaitingRequestsTheUserDidNotStart() {
        let requests = PluginsRequests()
        requests.enqueue([store("a"), store("b"), store("c")])
        requests.beginAnswering(store("a"))
        // The next one, pending while "a" shows, counts with those behind it.
        #expect(requests.skippableCount == 2)
        var ended: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: BrowserSession.webStoreInstallDidEndNotification, object: nil, queue: nil) { note in
            if let id = note.userInfo?["storeID"] as? String { ended.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        requests.skipQueued()
        #expect(requests.pending == nil && requests.queued.isEmpty)
        // Each dropped store request reports its end, as its sheet's close would.
        #expect(ended == ["b", "c"])
        // Requests the user started stay, also one that another start put back in line.
        requests.enqueue([store("d")])
        requests.request(store("first"))
        requests.request(store("second"))
        #expect(requests.skippableCount == 1)
        requests.skipQueued()
        #expect(requests.pending == store("second") && requests.queued == [store("first")])
        requests.beginAnswering(store("second"))
        requests.beginAnswering(store("first"))
        #expect(!requests.answeringIsQueued)
    }

    /// A request its list cannot answer, as a version request whose plugin is gone, is dropped and no longer counts as the user's.
    @Test func anAbandonedRequestIsNoLongerTheUsers() {
        let requests = PluginsRequests()
        requests.enqueue([store("b")])
        requests.request(store("a"))
        requests.abandon(store("a"))
        #expect(requests.pending == store("b") && requests.queued.isEmpty)
        requests.takeNext()
        requests.enqueue([store("a")])
        #expect(requests.skippableCount == 1)
    }

    @Test func aTwoRequestQueueOffersSkipForTheNextOne() {
        let requests = PluginsRequests()
        requests.enqueue([store("a"), store("b")])
        requests.beginAnswering(store("a"))
        #expect(requests.queued.isEmpty && requests.skippableCount == 1)
    }

    @Test func aListIsBusyWhileAnyOfItsSheetsShows() {
        #expect(!PluginListActivity().isBusy)
        #expect(PluginListActivity(installsElsewhere: true).isBusy)
        #expect(PluginListActivity(showsSheet: true).isBusy && PluginListActivity(isComposing: true).isBusy)
        #expect(PluginListActivity(isChoosing: true).isBusy && PluginListActivity(awaitsStoreClose: true).isBusy)
    }

    @Test func followingPersonasDropsRequestsWithoutTheSection() {
        let requests = PluginsRequests()
        let other = UUID()
        var ended: [Persona.ID] = []
        let observer = NotificationCenter.default.addObserver(forName: BrowserSession.webStoreInstallDidEndNotification, object: nil, queue: nil) { note in
            if let persona = note.userInfo?["persona"] as? Persona.ID { ended.append(persona) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let personas = CurrentValueSubject<[Persona], Never>([Persona(id: Persona.defaultID, name: "Default"), Persona(id: other, name: "Other")])
        requests.follow(personas)
        requests.enqueue([PluginsRequest(persona: other, space: nil, action: .installFromWebStore("a")), store("b")])
        personas.send([Persona(id: Persona.defaultID, name: "Default")])
        #expect(requests.pending == store("b"))
        #expect(ended == [other])
    }
}
