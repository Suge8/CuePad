#if os(macOS)
import CloudKit
import CueStore
@testable import CueSync
import Foundation
import Testing
@testable import CueBridge
@testable import CuePad

/// 会话的进程没了又起来、断了又接上：没开过新的一轮，它就还停在原来那一停，手机与 Mac 都不当成有新回复，也不把「等你」的弄丢；真有事才提示。
@Suite(.releasesLibraries)
struct WakeAlertTests {
    enum Waking: CaseIterable { case saying, cueSaying, renaming, compacting }

    @Test(arguments: Waking.allCases)
    func 叫醒睡着的会话_旧回答不再提示一遍_真有新回复照常提示(by waking: Waking) async throws {
        try await Rig.run { rig in
            let first = try await rig.connect()
            try await rig.answer("改好了", to: "修登录页", in: first)
            let stopped = try await rig.phoneRow()
            try await rig.listen()

            try await rig.sleep(first)
            rig.mac.host.behaviors[Rig.ref] = Self.compacts
            try await rig.wake(by: waking)
            #expect(rig.told.isEmpty, "还是原来那一停")
            #expect(try await rig.phoneRow().stateSince == stopped.stateSince)
            #expect(try await rig.row().notify == nil, "也不往手机推")

            try await rig.answer("又改了一处", to: "再改一处", in: try #require(rig.mac.host.extensions[Rig.ref]))
            try await eventually("真有新回复，两边都提示一次") { rig.told == ["mac": ["又改了一处"], "phone": ["又改了一处"]] }
        }
    }

    @Test(arguments: [WorkState.error, .interrupted])
    func 停在出错或中断的会话被改名叫醒_照样在等你_不再提示_起来后又出错或问他照常提示(state: WorkState) async throws {
        try await Rig.run { rig in
            let first = try await rig.connect()
            try await rig.answer("改好了", to: "修登录页", in: first)
            try await rig.work(in: first)
            if state == .error {
                first.setState(["kind": "error", "error": "Monthly usage limit reached"])
                try await eventually("出错写进库") { try await rig.row().state == .known(.error) }
                try await rig.sleep(first)
            } else {
                first.crash()
                try await eventually("中断写进库") { try await rig.row().state == .known(.interrupted) }
            }
            try await rig.land()
            let stopped = try await rig.phoneRow()
            #expect(try await rig.waiting() == [Rig.ref])
            try await rig.listen()

            try await rig.wake(by: .renaming)
            let woken = try await rig.phoneRow()
            #expect(rig.told.isEmpty)
            #expect((woken.state, woken.stateSince, woken.failure) == (stopped.state, stopped.stateSince, stopped.failure))
            #expect(try await rig.waiting() == [Rig.ref], "改个名字，等他的事还在")

            let second = try #require(rig.mac.host.extensions[Rig.ref])
            second.setState(state == .error ? ["kind": "error", "error": "No API key"] : ["kind": "waiting_user", "title": "要覆盖吗？"])
            try await eventually("新的一停写进库") { try await rig.row().stateSince > stopped.stateSince }
            try await rig.land()
            try await eventually("两边都提示一次") { rig.told.mapValues(\.count) == ["mac": 1, "phone": 1] }
        }
    }

    @Test func 连接断了进程还在_断着时做完的一轮_接回来照常提示() async throws {
        try await Rig.run { rig in
            let first = try await rig.connect()
            try await rig.work(in: first)
            let turn = try #require(try await rig.row().turnStartedAt)
            first.crash()
            try await eventually("断开时先记成中断") { try await rig.row().state == .known(.interrupted) }
            try await rig.land()
            try await rig.listen()

            rig.mac.host.behaviors[Rig.ref] = { $0.setState(["kind": "idle"], turnSince: turn) }
            try await rig.connect()
            try await rig.answered("改好了", to: "修登录页")
            try await eventually("两边都提示一次") { rig.told == ["mac": ["改好了"], "phone": ["改好了"]] }
        }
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

    /// 一台 Mac 与一部手机，经模拟云同步；一条会话手上有一件事。
    @MainActor
    final class Rig {
        static let ref = "s1"
        let mac: TestApp, phone: TestApp
        private(set) var told: [String: [String]] = [:]
        private var tasks: [Task<Void, any Error>] = []
        private var store: CueStore { mac.services.store }

        static func run(_ body: (Rig) async throws -> Void) async throws {
            let rig = Rig()
            try await rig.start()
            do { try await body(rig) } catch {
                await rig.stop()
                throw error
            }
            await rig.stop()
        }

        private init() {
            let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
            mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
            phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, host: "phone")
        }

        private func start() async throws {
            let changes = mac.bridge.changes(), services = mac.services!, host = TestApp.hostID
            tasks.append(Task { try await services.consumeSessionChanges(changes) })
            for side in [mac, phone] { side.services.startSync() }
            try await services.executor.start()
            _ = try await store.updateCueProfile {
                $0.hostID = host
                $0.enabledAt = .now
            }
            try await store.recordMacPresence(host: host) { true }
        }

        private func stop() async {
            for task in tasks { await task.stop() }
            tasks = []
        }

        func row() async throws -> SessionState { try #require(try await store.sessionState(Self.ref)) }
        func phoneRow() async throws -> SessionState { try #require(try await phone.services.store.sessionState(Self.ref)) }
        func waiting() async throws -> [String] { try await phone.services.store.sessionsAwaitingReply().map(\.sessionID) }

        func land() async throws {
            try await eventually("手机跟上了 Mac") {
                await self.mac.services.upload(SessionState.recordID(sessionID: Self.ref), CueProfile.recordID, MacPresence.recordID(host: TestApp.hostID))
                await self.phone.services.syncing.syncNow()
                let here = try await self.row(), there = try await self.phone.services.store.sessionState(Self.ref)
                return there.map { ($0.state, $0.stateSince, $0.answeredAt) == (here.state, here.stateSince, here.answeredAt) } == true
            }
        }

        @discardableResult
        func connect() async throws -> FakeExtension {
            let session = try await mac.host.connect(Self.ref, cwd: mac.directory.path)
            try await eventually("写进库") { try await self.store.sessionState(Self.ref) != nil }
            guard try await store.indexedSession(Self.ref) == nil else { return session }
            let file = try #require(mac.host.sessionFiles[Self.ref])
            try file.user("修登录页")
            try await store.upsertSession(
                IndexedSession(id: Self.ref, path: file.url.path, cwd: mac.directory.path, title: "登录页", lastActivityAt: .now), host: TestApp.hostID)
            let task = try await store.createTask("修登录页")
            try await store.bindSession(Self.ref, to: task.id)
            await mac.services.upload(task.id)
            return session
        }

        func work(in session: FakeExtension) async throws {
            await nextMillisecond()
            session.setState(["kind": "thinking"])
            try await eventually("开工写进库") { try await self.row().state.isWorking }
            try await land()
        }

        func answer(_ reply: String, to prompt: String, in session: FakeExtension) async throws {
            try await work(in: session)
            session.setState(["kind": "idle"])
            try await answered(reply, to: prompt)
        }

        func answered(_ reply: String, to prompt: String) async throws {
            try await eventually("歇下写进库") { try await self.row().state == .known(.settled) }
            try await store.writeTranscript(SessionTranscript(sessionID: Self.ref, messages: [], recap: Recap(lastPrompt: prompt, lastReply: reply, answeredAt: .now)))
            try await land()
        }

        func listen() async throws {
            for (name, side) in [("mac", mac), ("phone", phone)] {
                side.services.startSessionFeed()
                let stops = side.services.sessionFeed.stops()
                tasks.append(Task { for await stop in stops where !stop.alerts.isEmpty { self.told[name, default: []] += stop.alerts.map { $0.body ?? "" } } })
            }
            try await eventually("两边都在看着") { [mac, phone].allSatisfy { !$0.services.sessionFeed.live.isEmpty } }
        }

        func sleep(_ session: FakeExtension) async throws {
            session.close(bye: "quit")
            try await eventually("闲置退出了") { self.mac.bridge.session(sessionID: Self.ref) == nil }
            await nextMillisecond()
        }

        func wake(by waking: Waking) async throws {
            let away = phone.services!, target = SendTarget(kind: .piSession, name: "登录页", ref: Self.ref), host = TestApp.hostID
            let request = switch waking {
            case .saying: try await away.store.requestDelivery("再改一处", to: target, on: host)
            case .cueSaying: try await store.requestDelivery("再改一处", to: target, on: host, cue: true)
            case .renaming: try await away.configure(SessionConfig(name: "登录页改版"), for: SessionAddress(try await phoneRow()))
            case .compacting: try await away.store.requestDelivery("/compact", to: target, on: host, mode: .command)
            }
            if waking != .cueSaying { await away.upload(request.id) }
            if waking == .saying { #expect(try await waiting().isEmpty, "话还在路上，不算等他") }
            await mac.services.syncing.syncNow()
            let done = try await eventually(store, { try $0.deliveryRequest(request.id) }, until: { $0?.isOpen == false })
            #expect(done?.status == .known(.succeeded))
            try await eventually("进程起来了") { self.mac.bridge.session(sessionID: Self.ref) != nil }
            await quietPeriod(.milliseconds(300))
            try await land()
            await quietPeriod(.milliseconds(300))
        }
    }
}
#endif
