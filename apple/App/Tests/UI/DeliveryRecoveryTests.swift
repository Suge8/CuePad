#if os(macOS)
import CueAgent
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad
@testable import CueBridge
@testable import CueStore

@MainActor
@Suite(.releasesLibraries)
struct DeliveryRecoveryTests {
    let clock = ManualTiming()
    private func outcome(_ request: DeliveryRequest, in store: CueStore) async throws -> DeliveryRequest { try await clock.outlast(request, in: store) }

    private func session(_ app: TestApp, reply: String) async throws -> (SessionState, FakeExtension) {
        let id = UUID().uuidString.lowercased()
        let ext = try await app.host.connect(id, cwd: app.directory.path)
        ext.onCommand = { _, command in
            guard command["t"] as? String == "send" else { return ["ok": true] }
            switch reply {
            case "timeout": return nil
            case "failed": return ["ok": false, "error": "failed: 写入时连接断开"]
            default: return ["ok": true]
            }
        }
        let recorder = try await app.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: id, state: .settled)
        return (try #require(try await app.services.store.allSessionStates().first { $0.sessionID == id }), ext)
    }

    private func say(_ text: String, to session: SessionState, app: TestApp) async throws -> DeliveryRequest {
        let box = app.services.settings.replyDraftBinding(for: session.id)
        box.wrappedValue = ComposerDraft(text: text)
        await Workspace(services: app.services).speak(to: .session(session, mode: .send), from: box) { $0.stored }.value
        return try #require(try await app.services.store.deliveryRequests().first { $0.content == text })
    }

    private func history(_ messages: [SessionMessage], session: String, app: TestApp) async throws {
        let file = app.directory.appending(path: "late.jsonl"), log = SessionFile(url: file, sessionID: session, cwd: app.directory.path)
        try log.reset()
        for message in messages { try log.user(message.text, delivery: message.deliveryID) }
        let update = try History.index(file: file, agent: .pi, from: nil, files: app.services.store.files)
        await app.services.consumeHistory(AsyncStream { $0.yield(.updated(update)); $0.finish() }, agent: .pi)
    }

    @Test(arguments: ["timeout", "failed", "ack"])
    func 会话里没有就是没送到_能重发_点两下也只多一句_晚到的记录照样改判(reply: String) async throws {
        let app = TestApp(timing: clock.timing), store = app.services.store
        let (target, ext) = try await session(app, reply: reply)
        defer { ext.close(bye: "quit") }
        let request = try await say("从中断的地方继续", to: target, app: app)
        try await app.services.executor.start()
        let lost = reply == "failed" ? try await store.outcome(of: request) : try await outcome(request, in: store)
        #expect(lost.failure == (reply == "failed" ? "写入时连接断开" : DeliveryRequest.lostReason.text))
        #expect(ext.messages.map(\.text) == ["从中断的地方继续"], "同一个编号再问，Agent 不会多收一句")

        if reply == "ack" {
            try await history(ext.messages, session: target.sessionID, app: app)
            let digest = try await SessionDigest.read(target.id, sessionID: target.sessionID, from: store)
            #expect(digest.messages.filter { $0.role == .known(.user) }.map(\.text) == ["从中断的地方继续"])
            #expect(Chat.outgoing(digest.deliveries, messages: digest.messages).isEmpty)
        } else {
            let workspace = Workspace(services: app.services), box = app.services.settings.replyDraftBinding(for: target.id)
            for _ in 0..<2 { await workspace.resend(.request(lost), restoringInto: box).value }
            let again = try await store.deliveryRequests(toSession: target.sessionID)
            #expect(again.count == 1 && again.first?.id != request.id, "重发换掉没送到的那句，第二下不再发")
        }
        await app.services.executor.beginStop()()
    }

    @Test func 重开时手上没办完的话以原编号再交_旧的pending同步回来也只有一句() async throws {
        let app = TestApp(timing: clock.timing), store = app.services.store
        let (target, ext) = try await session(app, reply: "ack")
        defer { ext.close(bye: "quit") }
        let request = try await say("不要再上传一次", to: target, app: app)
        var old = try #require(try await store.syncRow(recordName: request.id.uuidString.lowercased()))
        try RawDB(app.services.location.databaseURL).exec(
            "UPDATE deliveryRequests SET status = 'executing', handledBy = '\(TestApp.hostID)', deadlineAt = createdAt - 1000")
        try await app.services.executor.start()
        try await eventually("以原编号交了") { ext.messages.map(\.deliveryID) == [request.id.uuidString] }
        old.fields["modifiedAt"] = .int(Int64(Date.now.addingTimeInterval(60).timeIntervalSince1970 * 1000))
        #expect(try await store.applyRemote([.save(old, systemFields: Data())]).isEmpty)
        try await history(ext.messages, session: target.sessionID, app: app)
        #expect(try await outcome(request, in: store).status == .known(.succeeded))
        #expect(ext.messages.count == 1)
        await app.services.executor.beginStop()()
    }

    @Test func 先同步到真实消息也能确认原请求_不等弱ACK再次回来() async throws {
        let mac = TestApp(timing: clock.timing), phone = TestApp(host: "phone"), store = mac.services.store
        let (target, ext) = try await session(mac, reply: "ack")
        defer { ext.close(bye: "quit") }
        let request = try await say("只上传一次结果", to: target, app: phone)
        let pending = try #require(try await phone.services.store.syncRow(recordName: request.id.uuidString.lowercased()))
        #expect(try await store.applyRemote([.save(pending, systemFields: Data())]).isEmpty)
        try await mac.services.executor.start()
        _ = try await outcome(request, in: store)
        try await history(ext.messages, session: target.sessionID, app: mac)
        let message = try #require(try await store.chatMessages(of: target.sessionID).first)
        let row = try #require(try await store.syncRow(recordName: message.id.uuidString.lowercased()))
        #expect(try await phone.services.store.applyRemote([.save(row, systemFields: Data())]).isEmpty)
        let arrived = try #require(try await phone.services.store.latest(of: request))
        #expect(Said.request(arrived).trip(at: .always()) == .delivered)
        let digest = try await SessionDigest.read(target.id, sessionID: target.sessionID, from: phone.services.store)
        #expect(Chat.outgoing(digest.deliveries, messages: digest.messages).isEmpty)
        #expect(digest.messages.map(\.text) == ["只上传一次结果"])
        await mac.services.executor.beginStop()()
    }

    @Test func 托管的那家读到了就算送到() async throws {
        let app = TestApp(timing: clock.timing), store = app.services.store
        app.claude.host("other", state: .settled)
        try await StateRecorder(store: store, hostID: TestApp.hostID).update(sessionID: "other", state: .settled, agent: .claudeCode)
        let target = try #require(try await store.allSessionStates().first)
        let request = try await say("继续检查结果", to: target, app: app)
        try await app.services.executor.start()
        let done = try await outcome(request, in: store)
        #expect(done.status == .known(.succeeded))
        #expect(app.claude.messages.map(\.text) == ["继续检查结果"])
        await app.services.executor.beginStop()()
    }

    /// Cue 排着的话，派发时赶上他刚开的一轮：并进去，不停它，这一轮还是他开的；做完手上那一步读到了才算送到
    @Test func Cue排着的话赶上他新开的一轮_并进去不打断() async throws {
        let app = TestApp(timing: clock.timing), store = app.services.store
        let (target, ext) = try await session(app, reply: "ack")
        defer { ext.close(bye: "quit") }
        let task = try await store.createTask("修复发布")
        try await store.bindSession(target.sessionID, to: task.id)
        let host = TestApp.hostID
        try await store.updateCueProfile { $0.hostID = host; $0.enabledAt = .now }
        let cue = CueTools(store: store, wait: 0)
        _ = await cue.call("task", ["action": "say", "task": task.id.uuidString, "text": "先检查一次"])
        let first = try #require(try await store.deliveryRequests().first)
        try await app.services.executor.start()
        _ = try await outcome(first, in: store)
        await app.services.executor.beginStop()()
        try await history(ext.messages, session: target.sessionID, app: app)
        ext.setState(["kind": "thinking"])
        try await eventually("宿主开始 Cue 的一轮") { app.bridge.session(id: ext.id)?.turnStartedAt != nil }
        let began = try #require(app.bridge.session(id: ext.id)?.turnStartedAt)
        let recorder = try await app.runtimeRecorder(on: host)
        try await recorder.update(sessionID: target.sessionID, state: .thinking, turnStartedAt: began, turnOpener: TurnOpener(delivery: first.id, cue: true))
        let queued = try #require(await cue.call("task", ["action": "say", "task": task.id.uuidString, "text": "接着检查上传"]))
        #expect(!queued.isError)
        let second = try #require(try await store.deliveryRequests().first { $0.id != first.id })

        let newTurn = Int64(began.addingTimeInterval(1).timeIntervalSince1970 * 1000)
        ext.sendRaw(#"{"t":"state","state":{"kind":"thinking","since":\#(newTurn),"turnSince":\#(newTurn),"opener":{"delivery":"\#(UUID().uuidString)","cue":false}}}"#)
        try await eventually("桥看到后来的一轮") { app.bridge.session(id: ext.id)?.turnStartedAt != began }
        try await app.services.executor.start()
        try await eventually("并进去了") { ext.messages.map(\.text) == ["先检查一次", "接着检查上传"] }
        #expect(try await store.deliveryRequest(second.id)?.isOpen == true)
        try await history(ext.messages, session: target.sessionID, app: app)
        #expect(try await store.outcome(of: second).status == .known(.succeeded))
        #expect(!ext.commands.contains { $0.json["t"] as? String == "abort" })
        let session = app.bridge.session(id: ext.id)
        #expect(session?.state == .thinking && session?.turnOpener?.cue == false)
        await app.services.executor.beginStop()()
    }

    @Test func Cue超时后的历史补齐来源_清理请求后仍保留_不抢后来手动绑定() async throws {
        let app = TestApp(timing: clock.timing), store = app.services.store
        let (target, ext) = try await session(app, reply: "timeout")
        defer { ext.close(bye: "quit") }
        let task = try await store.createTask("修复发布")
        try await store.bindSession(target.sessionID, to: task.id)
        let host = TestApp.hostID
        try await store.updateCueProfile { $0.hostID = host; $0.enabledAt = .now }
        let result = try #require(await CueTools(store: store, wait: 0).call("task", [
            "action": "say", "task": task.id.uuidString, "text": "接着检查发布结果",
        ]))
        #expect(!result.isError)
        #expect(result.text.contains("尚未确认") && result.text.contains("可能已经执行"))
        #expect(!result.text.contains("还没送达") && !result.text.contains("结果会写进变化"))
        let request = try #require(try await store.deliveryRequests().first)
        try await app.services.executor.start()
        try await eventually("话交给了宿主") { ext.messages.count == 1 }
        _ = try await outcome(request, in: store)
        let workspace = Workspace(services: app.services), taskID = task.id
        try await StateRecorder(store: store, hostID: host).update(sessionID: "later-session", state: .thinking)
        workspace.perform { try await $0.bindSession("later-session", to: taskID) }
        try await eventually("手动改绑生效") { try await store.leafSession(taskID) == "later-session" }
        try await history(ext.messages, session: target.sessionID, app: app)
        #expect(try await store.leafSession(task.id) == "later-session")
        let digest = try await SessionDigest.read(target.id, sessionID: target.sessionID, from: store)
        #expect(digest.origins == [request.id: .cue])
        try await store.deleteDelivery(request.id)
        try await history(ext.messages, session: target.sessionID, app: app)
        let reloaded = try await SessionDigest.read(target.id, sessionID: target.sessionID, from: store)
        #expect(reloaded.origins == [request.id: .cue])
        #expect(try await store.leafSession(task.id) == "later-session")
        #expect(try RawDB(app.services.location.databaseURL).count("sendRecords") == 1)
        await app.services.executor.beginStop()()
    }
}
#endif
