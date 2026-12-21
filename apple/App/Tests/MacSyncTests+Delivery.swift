#if os(macOS)
import CloudKit
@testable import CueStore
import CueText
@testable import CueSync
import Foundation
import Testing
@testable import CuePad

@testable import CueBridge

extension MacSyncTests {
    func awaitFinished(_ id: UUID) async throws -> DeliveryRequest {
        let request = try await eventually(services.store, { try $0.deliveryRequest(id) }, until: { $0?.isOpen == false })
        return try #require(request)
    }

    @Test func 手机的控制请求交给桥按各自的通道执行_不写发送记录() async throws {
        try await services.executor.start()
        let store = services.store, host = TestApp.hostID
        func target(_ ref: String) -> SendTarget { SendTarget(kind: .piSession, name: "app", ref: ref) }
        let cases: [(ref: String, received: String, request: () async throws -> DeliveryRequest, sent: ([String: Any]) -> Bool)] = [
            ("command", "command", { try await store.requestDelivery("/greet world", to: target("command"), on: host, mode: .command) },
             { $0["text"] as? String == "/greet world" }),
            ("answer", "answer", { try await store.requestAnswer(Answer(promptID: "p-1", value: .option("覆盖")), to: target("answer"), on: host) },
             { $0["promptId"] as? String == "p-1" && $0["value"] as? String == "覆盖" }),
            ("config", "config", {
                try await store.requestConfig(SessionConfig(model: ModelKey(provider: "anthropic", id: "opus"), thinking: .high), to: target("config"), on: host)
            }, { $0["model"] as? [String: String] == ["provider": "anthropic", "id": "opus"] && $0["thinking"] as? String == "high" }),
            ("end", "end", { try await store.requestEnd(of: target("end"), on: host) }, { _ in true }),
            ("stop", "abort", { try await store.requestStop(of: target("stop"), on: host) }, { _ in true }),
        ]
        for c in cases {
            let ext = try await rig.host.connect(c.ref, cwd: "/work/app", busy: true)
            let done = try await awaitFinished(try await c.request().id)
            #expect(done.status == .known(.succeeded), "\(c.ref)")
            #expect(ext.received == [c.received], "\(c.ref)")
            #expect(ext.commands.last.map { c.sent($0.json) } == true, "\(c.ref)")
        }
        #expect(rig.host.calls.isEmpty)
        #expect(try RawDB(services.location.databaseURL).count("sendRecords") == 0)
    }

    @Test func 看不了图的会话收到图片的路径() async throws {
        let blind = try await rig.host.connect("sess-1", cwd: "/work/app", seesImages: false)
        let png = pngData(shade: 0.4)
        let key = try services.store.files.store(png)
        try await services.executor.start()

        let request = try await services.store.requestDelivery(
            "按这张改\n\(CueFormat.imageMarkup(key: key))", to: SendTarget(kind: .piSession, name: "app", ref: "sess-1"), on: TestApp.hostID)
        #expect(try await awaitFinished(request.id).status == .known(.succeeded))
        let path = try #require(services.store.files.fileURL(for: key)).path(percentEncoded: false)
        #expect(blind.messages == [SessionMessage(text: "按这张改\n附件：图片.png（\(path)）", deliveryID: request.id.uuidString)])
    }

    @Test func 斜杠命令带卡片只关联卡片_带的图片写成路径() async throws {
        let ext = try await rig.host.connect("sess-1", cwd: "/work/app")
        let task = try await services.store.createTask("改登录")
        try await services.executor.start()
        let target = SendTarget(kind: .piSession, name: "app", ref: "sess-1")

        let request = try await services.store.requestDelivery("/greet\n\n改登录", to: target, on: TestApp.hostID, mode: .command, card: task.id)
        _ = try await awaitFinished(request.id)
        let linked = try #require(try await services.store.card(task.id))
        #expect(linked.piSessionID == "sess-1" && linked.status == .inProgress)
        #expect(try RawDB(services.location.databaseURL).count("sendRecords") == 0)

        let key = try services.store.files.store(pngData(shade: 0.3))
        let image = try await services.store.requestDelivery("/greet\n\n![](cuepad://file/\(key))", to: target, on: TestApp.hostID, mode: .command)
        #expect(try await awaitFinished(image.id).status == .known(.succeeded))
        let path = try #require(services.store.files.fileURL(for: key)).path(percentEncoded: false)
        #expect(ext.commands.last?.json["text"] as? String == "/greet\n\n附件：图片.png（\(path)）", "\(ext.commands.last?.json ?? [:])")
    }

    @Test(arguments: [DeliveryMode.end, .stop])
    func 结束或停止已经结束的会话直接成功_不恢复(mode: DeliveryMode) async throws {
        try await services.executor.start()

        let target = SendTarget(kind: .piSession, name: "app", ref: "old")
        let request = mode == .end
            ? try await services.store.requestEnd(of: target, on: TestApp.hostID)
            : try await services.store.requestStop(of: target, on: TestApp.hostID)
        let done = try await awaitFinished(request.id)

        #expect(done.status == .known(.succeeded))
        #expect(rig.host.calls.isEmpty)
    }

    @Test
    func 请求停止_结束_改配置写给会话所在的Mac() async throws {
        try await StateRecorder(store: services.store, hostID: "mac-other").update(sessionID: "far", state: .thinking, title: "远处")
        let session = try #require(try await services.store.allSessionStates().first)
        let stop = try await services.stop(SessionAddress(session))
        #expect(stop.hostID == "mac-other" && stop.mode == .known(.stop) && stop.target.ref == "far")

        let end = try await services.end(session)
        #expect(end.hostID == "mac-other" && end.mode == .known(.end) && end.target.ref == "far")

        let config = try await services.configure(SessionConfig(thinking: .low), for: SessionAddress(session))
        #expect(config.hostID == "mac-other" && config.config == SessionConfig(thinking: .low) && config.target.ref == "far")
    }

    @Test
    func 主动拉取的条件_没有连着的会话时不因旧记录而拉_有本机待执行请求时拉() async throws {
        try await StateRecorder(store: services.store, hostID: TestApp.hostID).update(sessionID: "stale", state: .settled, title: "旧会话")
        services.startSpeechClock()
        let waiting = Watch(services.syncing.pollingCondition())
        #expect(try await waiting.next("没有可拉的事时给出空节奏") == .some(nil))

        _ = try await services.store.requestDelivery(
            "hi", to: SendTarget(kind: .piSession, name: "app", ref: "sess-1"), on: TestApp.hostID)
        while try await waiting.next("有待执行请求后给出拉取节奏") == .some(nil) {}
        #expect(services.pollingCadence != nil)
    }

    /// Cue 值班没有尽头：只有它在等时按闲着算，中转连不上时每 30 秒拉，不是有东西在路上的 2 秒；没网时不拉
    @Test
    func 主动拉取的条件_只有Cue在这台值班_中转连不上时每30秒拉_没网时不拉() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let rig = TestApp(sync: .built({ CloudSync(store: $0) { cloud } }, relay: URL(string: "ws://127.0.0.1:9/v1")!))
        let services: AppServices = rig.services
        try await services.store.updateCueProfile { [hostID = TestApp.hostID] in
            $0.hostID = hostID
            $0.enabledAt = .now
        }
        services.start()
        try await eventually("Cue 在这台值班") { services.cue.onDuty }
        try await eventually("中转连不上") { services.relay?.isDown == true }
        #expect(services.bridge.slots.isEmpty && !services.hasOpenDeliveries)
        #expect(services.pollingCadence == SyncPoller.Cadence(every: .seconds(30)))

        services.online = false
        #expect(services.pollingCadence == nil)
    }

    @Test func 旧版本写来的发到应用请求按失败写回() async throws {
        try await services.executor.start()

        let request = try await services.store.requestDelivery(
            "hi", to: SendTarget(kind: .unknown("app"), name: "Ghostty", ref: "com.mitchellh.ghostty"), on: TestApp.hostID)
        let done = try await awaitFinished(request.id)

        #expect(done.status == .known(.failed))
        #expect(try RawDB(services.location.databaseURL).count("sendRecords") == 0)
    }
}
#endif
