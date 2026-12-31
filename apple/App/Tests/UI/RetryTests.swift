#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct RetryTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    @Test func 重试_当场在路上_Mac让扩展重跑_对话里不多一句话() async throws {
        let ext = try await app.host.connect("atlas", cwd: "/work/atlas")
        ext.setState(["kind": "error", "error": "fetch failed"])
        try await StateRecorder(store: store, hostID: TestApp.hostID).update(
            sessionID: "atlas", state: .error, detail: "fetch failed", fault: Fault(.other, at: Fault.Source(agent: .pi, provider: "anthropic")), title: "atlas", directory: "/work/atlas")
        let session = try #require(try await store.allSessionStates().first)
        #expect(SessionRescue.of(session, needsYou: false) == [.retry])

        let workspace = Workspace(services: app.services)
        workspace.retry(session)
        workspace.retry(session)
        let request = try #require(try await eventually(store, { try $0.deliveryRequests(toSession: "atlas").last }) { $0 != nil })
        #expect(request.mode == .known(.retry) && request.hostID == TestApp.hostID)
        let item = try #require(try await store.sessionPage(SessionQuery()).items.first)
        #expect(workspace.shown(item).status == .delivery(.inTransit(.sending)))

        try await app.services.executor.start()
        #expect(try await store.outcome(of: request).status == .known(.succeeded))
        #expect(ext.received == ["retry"])
        #expect(try await store.deliveryRequests(toSession: "atlas").count == 1)
        #expect(try RawDB(app.services.location.databaseURL).count("sendRecords") == 0)
    }
}
#endif
