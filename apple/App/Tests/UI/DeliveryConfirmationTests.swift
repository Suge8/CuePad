#if os(macOS)
import CueTestSupport
import Foundation
import Testing
@testable import CuePad
@testable import CueBridge
@testable import CueStore

@MainActor
@Suite(.releasesLibraries)
struct DeliveryConfirmationTests {
    func session(_ app: TestApp) async throws -> (SessionState, FakeExtension, URL) {
        try await app.connect(.pi)
        app.services.start()
        let id = UUID().uuidString.lowercased()
        let file = app.piPaths.sessionsDirectory.appending(path: "--demo--/\(id).jsonl")
        try Self.write([], session: id, cwd: app.directory.path, to: file)
        let ext = try await app.host.connect(id, cwd: app.directory.path, sessionFile: file.path)
        ext.onCommand = { _, _ in ["ok": true] }
        let recorder = try await app.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: id, state: .settled)
        return (try #require(try await app.services.store.allSessionStates().first { $0.sessionID == id }), ext, file)
    }

    func say(_ text: String, to target: SessionState, in app: TestApp) async throws -> DeliveryRequest {
        let box = app.services.settings.replyDraftBinding(for: target.id)
        box.wrappedValue = ComposerDraft(text: text)
        await Workspace(services: app.services).speak(to: .session(target, mode: .send), from: box) { $0.stored }.value
        return try #require(try await app.services.store.deliveryRequests().first { $0.content == text })
    }

    nonisolated static func write(_ messages: [SessionMessage], session: String, cwd: String, to file: URL) throws {
        let log = SessionFile(url: file, sessionID: session, cwd: cwd)
        try log.reset()
        for message in messages { try log.user(message.text, delivery: message.deliveryID) }
    }

    func settledDispatch(_ request: DeliveryRequest, in app: TestApp) async throws -> DeliveryRequest {
        try await eventually("派发阶段结束") {
            guard let status = try await app.services.store.deliveryRequest(request.id)?.status.known else { return false }
            return status == .confirming || !DeliveryStatus.open.contains(status)
        }
        return try #require(try await app.services.store.deliveryRequest(request.id))
    }

    @Test(arguments: [false, true])
    func ACK前后真实用户消息都自动确认_不等回答_不闪未确认(beforeACK: Bool) async throws {
        let app = TestApp(), store = app.services.store
        let (target, ext, file) = try await session(app)
        defer { ext.close(bye: "quit") }
        if beforeACK {
            let cwd = app.directory.path, session = target.sessionID
            ext.onCommand = { _, command in
                if command["t"] as? String == "send" {
                    let message = SessionMessage(text: command["text"] as? String ?? "", deliveryID: command["deliveryId"] as? String)
                    do { try Self.write([message], session: session, cwd: cwd, to: file) }
                    catch { return ["ok": false, "error": "failed: \(error)"] }
                }
                return ["ok": true]
            }
        }
        let request = try await say("只等我这句话落盘", to: target, in: app)
        try await app.services.executor.start()
        let waiting = try await settledDispatch(request, in: app)
        #expect(Speech.trip(waiting, at: .always(localHost: TestApp.hostID)).unconfirmedReason == nil)
        if !beforeACK {
            #expect(Speech.trip(waiting, at: .always(localHost: TestApp.hostID)).inTransit)
            try Self.write(ext.messages, session: target.sessionID, cwd: app.directory.path, to: file)
        }
        let arrived = try await store.outcome(of: request)
        #expect(arrived.status == .known(.succeeded))
        #expect(try await store.chatMessages(of: target.sessionID).map(\.text) == ["只等我这句话落盘"])
        #expect(ext.messages.count == 1)
        await app.services.executor.beginStop()()
    }

    @Test(arguments: [false, true])
    func 一处等历史不占投送通道_另一处能先收到话(uploadStuck: Bool) async throws {
        let app = TestApp(), store = app.services.store
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let (first, extA, _) = try await session(app)
        let (second, extB, fileB) = try await session(app)
        defer { extA.close(bye: "quit"); extB.close(bye: "quit") }
        let cwd = app.directory.path, sessionB = second.sessionID
        extB.onCommand = { _, command in
            if command["t"] as? String == "send" {
                do {
                    try Self.write([SessionMessage(text: command["text"] as? String ?? "", deliveryID: command["deliveryId"] as? String)], session: sessionB, cwd: cwd, to: fileB)
                } catch { return ["ok": false, "error": "failed: \(error)"] }
            }
            return ["ok": true]
        }
        let pendingA = try await say("等第一处写盘", to: first, in: app)
        if uploadStuck { app.sync.sendingGate.withLock { $0 = gate.stream } }
        try await app.services.executor.start()
        _ = try await settledDispatch(pendingA, in: app)
        let sendingB = Workspace(services: app.services).speak("第二处先完成", to: .session(second, mode: .send))
        defer { await sendingB.stop() }
        try await eventually("写下第二处的新意图") { try await store.deliveryRequests().contains { $0.content == "第二处先完成" } }
        let pendingB = try #require(try await store.deliveryRequests().first { $0.content == "第二处先完成" })
        try await eventually("第二处收到话，不等第一处的历史或上传") { extB.messages.count == 1 }
        #expect(try await store.outcome(of: pendingB).status == .known(.succeeded))
        let waitingA = try #require(try await store.deliveryRequest(pendingA.id))
        #expect(Speech.trip(waitingA, at: .always(localHost: TestApp.hostID)).inTransit)
        #expect(extA.messages.count == 1 && extB.messages.count == 1)
        await app.services.executor.beginStop()()
    }

    @Test(arguments: [DeliveryStatus.executing, .confirming])
    func 接收的Mac停在半路没回来_发送端一直是在路上_不替它判(stage: DeliveryStatus) async throws {
        let clock = ManualTiming()
        let mac = TestApp(timing: clock.timing), phone = TestApp(timing: clock.timing, host: "phone")
        let (target, ext, _) = try await session(mac)
        if stage == .executing { ext.onCommand = { _, command in command["t"] as? String == "send" ? nil : ["ok": true] } }
        defer { ext.close(bye: "quit") }
        let request = try await say("不依赖接收端活着", to: target, in: mac)
        try await mac.services.executor.start()
        try await eventually("停在这一步") { try await mac.services.store.deliveryRequest(request.id)?.status == .known(stage) && ext.messages.count == 1 }
        let row = try #require(try await mac.services.store.syncRow(recordName: request.id.uuidString.lowercased()))
        await mac.services.executor.beginStop()()
        mac.bridge.stop()
        #expect(try await phone.services.store.applyRemote([.save(row, systemFields: Data())]).isEmpty)
        clock.advance(.seconds(86_400))
        let received = try #require(try await phone.services.store.deliveryRequest(request.id))
        #expect(Speech.trip(received, at: .always(at: clock.now)).inTransit)
        #expect(ext.messages.count == 1)
    }
}
#endif
