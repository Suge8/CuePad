#if os(macOS)
import CueAgent
import CueTestSupport
import Foundation
import Testing
@testable import CuePad
@testable import CueBridge
@testable import CueStore

extension DeliveryConfirmationTests {
    @Test(arguments: [false, true])
    func ACK后真断线_记录里有就是送到_没有就叫醒它再交一次(hasMessage: Bool) async throws {
        let app = TestApp()
        let (target, ext, file) = try await session(app)
        defer { app.host.extensions[target.sessionID]?.close(bye: "quit") }
        let request = try await say("最后检查这句话", to: target, in: app)
        try await app.services.executor.start()
        #expect(try await settledDispatch(request, in: app).status == .known(.confirming))
        if hasMessage { try Self.write(ext.messages, session: target.sessionID, cwd: app.directory.path, to: file) }
        ext.close(bye: "quit")
        #expect(try await app.services.store.outcome(of: request).status == .known(.succeeded))
        #expect(try await app.services.store.chatMessages(of: target.sessionID).map(\.text) == ["最后检查这句话"])
        #expect(app.host.calls.count == (hasMessage ? 0 : 1))
        await app.services.executor.beginStop()()
    }

    @Test func App停止收齐确认任务_重开只核对且不续期_恢复消息自动接替原气泡() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let (target, ext, file) = try await session(app)
        defer { ext.close(bye: "quit") }
        let request = try await say("重开仍只有这个意图", to: target, in: app)
        try await app.services.executor.start()
        let before = try await settledDispatch(request, in: app)
        let due = try #require(before.deadlineAt)
        #expect(before.status == .known(.confirming))
        await app.services.executor.beginStop()()
        let stopped = try #require(try await app.services.store.deliveryRequest(request.id))
        #expect(stopped.status == .known(.confirming) && stopped.deadlineAt == due)
        let services = app.relaunch()
        services.start()
        clock.advance(.seconds(20))
        try await services.executor.start()
        let other = try await app.host.connect("other", cwd: app.directory.path)
        let recorder = try await app.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: "other", state: .settled)
        let targetB = try #require(try await services.store.allSessionStates().first { $0.sessionID == "other" })
        let next = try await say("另一个会话照常工作", to: targetB, in: app)
        #expect(try await services.store.outcome(of: next).status == .known(.succeeded))
        let resumed = try #require(try await services.store.deliveryRequest(request.id))
        #expect(resumed.status == .known(.confirming) && resumed.deadlineAt == due)
        try Self.write(ext.messages, session: target.sessionID, cwd: app.directory.path, to: file)
        #expect(try await services.store.outcome(of: request).status == .known(.succeeded))
        #expect(try await services.store.chatMessages(of: target.sessionID).map(\.text) == ["重开仍只有这个意图"])
        #expect(ext.messages.count == 1)
        other.close(bye: "quit")
        await services.executor.beginStop()()
    }

    @Test func 收下了却一直没落进会话_说没送到_晚到的记录自动改判_不抢后来绑定且保留Cue来源() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let (target, ext, file) = try await session(app)
        defer { ext.close(bye: "quit") }
        let store = app.services.store
        let task = try await store.createTask("修复发布")
        try await store.bindSession(target.sessionID, to: task.id)
        let host = TestApp.hostID
        try await store.updateCueProfile { $0.hostID = host; $0.enabledAt = .now }
        _ = try #require(await CueTools(store: store, wait: 0).call("task", ["action": "say", "task": task.id.uuidString, "text": "核实发布结果"]))
        let request = try #require(try await store.deliveryRequests().first { $0.mode == .known(.send) })
        let before = try await settledDispatch(request, in: app)
        #expect(before.status == .known(.confirming))
        let due = try #require(before.deadlineAt)
        #expect(try await clock.outlast(request, in: store).reason == DeliveryRequest.lostReason)
        let workspace = Workspace(services: app.services), taskID = task.id
        try await StateRecorder(store: store, hostID: host).update(sessionID: "later-session", state: .thinking)
        workspace.perform { try await $0.bindSession("later-session", to: taskID) }
        try await eventually("用户后来手动绑定完成") { try await store.leafSession(taskID) == "later-session" }
        try Self.write(ext.messages, session: target.sessionID, cwd: app.directory.path, to: file)
        try await eventually("常规真实历史订阅纠正超时") { try await store.deliveryRequest(request.id)?.status == .known(.succeeded) }
        #expect(try await store.leafSession(taskID) == "later-session")
        let digest = try await SessionDigest.read(target.id, sessionID: target.sessionID, from: store)
        #expect(digest.origins == [request.id: .cue] && digest.messages.map(\.text) == ["核实发布结果"])
        #expect(try await store.deliveryRequest(request.id)?.deadlineAt == due)
        #expect(ext.messages.count == 1)
        await app.services.executor.beginStop()()
    }
}
#endif
