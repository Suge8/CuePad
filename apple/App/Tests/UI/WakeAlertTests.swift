#if os(macOS)
import CloudKit
import CueStore
@testable import CueSync
import Foundation
import Testing
@testable import CueBridge
@testable import CuePad

/// 闲置退出了进程的会话被重新叫起来：它还停在原来那一停，手机与 Mac 都不当成有新回复；真做完了一轮才提示。
@Suite(.releasesLibraries)
struct WakeAlertTests {
    enum Waking: CaseIterable { case saying, renaming, compacting }

    private static let ref = "s1"

    @Test(arguments: Waking.allCases)
    func 手机叫醒睡着的会话_旧回答不再提示一遍_真有新回复照常提示(by waking: Waking) async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, host: "phone")
        let store = mac.services.store, host = TestApp.hostID, stateID = SessionState.recordID(sessionID: Self.ref)
        let changes = mac.bridge.changes()
        let recording = Task { try await mac.services.consumeSessionChanges(changes) }
        defer { await recording.stop() }
        for side in [mac, phone] { side.services.startSync() }
        try await mac.services.executor.start()
        _ = try await store.updateCueProfile {
            $0.hostID = host
            $0.enabledAt = .now
        }
        try await store.recordMacPresence(host: host) { true }

        func land() async throws {
            await mac.services.upload(stateID, CueProfile.recordID, MacPresence.recordID(host: host))
            await phone.services.syncing.syncNow()
        }
        func answer(_ reply: String, to prompt: String, in session: FakeExtension) async throws {
            session.setState(["kind": "thinking"])
            try await eventually("开工写进库") { try await store.sessionState(Self.ref)?.state.isWorking == true }
            try await land()
            session.setState(["kind": "idle"])
            try await eventually("歇下写进库") { try await store.sessionState(Self.ref)?.state == .known(.settled) }
            try #require(mac.host.sessionFiles[Self.ref]).reply(reply)
            try await store.writeTranscript(SessionTranscript(sessionID: Self.ref, messages: [], recap: Recap(lastPrompt: prompt, lastReply: reply, answeredAt: .now)))
            try await land()
        }
        func waiting() async throws -> [String] { try await phone.services.store.sessionsAwaitingReply().map(\.sessionID) }
        func ask(_ text: String) async throws {
            let session = try #require(try await phone.services.store.sessionState(Self.ref))
            let target = SendTarget(kind: .piSession, name: session.title, ref: Self.ref)
            let request = switch waking {
            case .saying: try await phone.services.store.requestDelivery(text, to: target, on: session.hostID)
            case .renaming: try await phone.services.configure(SessionConfig(name: text), for: SessionAddress(session))
            case .compacting: try await phone.services.store.requestDelivery("/compact", to: target, on: session.hostID, mode: .command)
            }
            await phone.services.upload(request.id)
            if waking == .saying { #expect(try await waiting().isEmpty, "话还在路上，不算等他") }
            await mac.services.syncing.syncNow()
            let done = try await eventually(store, { try $0.deliveryRequest(request.id) }, until: { $0?.isOpen == false })
            #expect(done?.status == .known(.succeeded))
        }

        let first = try await mac.host.connect(Self.ref, cwd: mac.directory.path)
        try await store.upsertSession(
            IndexedSession(id: Self.ref, path: try #require(mac.host.sessionFiles[Self.ref]).url.path, cwd: mac.directory.path, title: "登录页", lastActivityAt: .now),
            host: host)
        let task = try await store.createTask("修登录页")
        try await store.bindSession(Self.ref, to: task.id)
        await mac.services.upload(task.id)
        try await answer("改好了", to: "修登录页", in: first)
        #expect(try await waiting() == [Self.ref])
        let stopped = try #require(try await phone.services.store.sessionState(Self.ref)?.stateSince)

        var told: [ObjectIdentifier: [String]] = [:]
        let listening = [mac, phone].map { side in
            side.services.startSessionFeed()
            let stops = side.services.sessionFeed.stops()
            return Task { for await stop in stops { told[ObjectIdentifier(side), default: []] += stop.alerts.map { $0.body ?? "" } } }
        }
        defer { for task in listening { await task.stop() } }

        first.close(bye: "quit")
        try await eventually("闲置退出了") { mac.bridge.session(sessionID: Self.ref) == nil }
        try await eventually("两边都在看着") { [mac, phone].allSatisfy { !$0.services.sessionFeed.live.isEmpty } }
        mac.host.behaviors[Self.ref] = Self.compacts
        try await ask("再改一处")
        try await eventually("进程起来了") { mac.bridge.session(sessionID: Self.ref)?.state == .settled }
        await quietPeriod(.milliseconds(300))
        try await land()
        await quietPeriod(.milliseconds(300))
        #expect(told.isEmpty, "还是原来那一停：\(told)")
        #expect(mac.bridge.session(sessionID: Self.ref)?.stateSince.stored == stopped.stored)
        #expect(try await phone.services.store.sessionState(Self.ref)?.stateSince == stopped)
        #expect(try await store.sessionState(Self.ref)?.notify == nil, "也不往手机推")

        try await answer("又改了一处", to: "再改一处", in: try #require(mac.host.extensions[Self.ref]))
        try await eventually("真有新回复，两边都提示一次") { [mac, phone].allSatisfy { told[ObjectIdentifier($0)] == ["又改了一处"] } }
    }

    /// 压缩前后照真扩展报：压完回到起进程那一刻的起点（`beforeCompaction`）。
    private static func compacts(_ session: FakeExtension) {
        let started = FakeExtension.nowMillis
        session.setState(["kind": "idle", "since": started])
        let handle = session.onCommand
        session.onCommand = { [weak session] connection, command in
            if command["text"] as? String == "/compact" {
                session?.setState(["kind": "compacting"])
                session?.setState(["kind": "idle", "since": started])
            }
            return handle(connection, command)
        }
    }
}
#endif
