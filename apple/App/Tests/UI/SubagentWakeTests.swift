#if os(macOS)
import CueAgent
import CueStore
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@Suite(.releasesLibraries, .pinnedPi)
@MainActor
struct SubagentWakeTests {
    @Test func 等子代理不叫醒_结果交回那一轮回答晚到也只叫醒一次() async throws {
        let rig = try await CueHostTests.Rig()
        let store = rig.store
        let workspace = Workspace(services: rig.services)
        try await say("请建个任务并开工", in: workspace, rig)
        try await eventually("请了 Mac 开新会话") { rig.model.answered("开新会话") }
        try await rig.roundDone()
        try await eventually("执行器开出会话") { !rig.app.host.extensions.isEmpty }
        let session = try #require(rig.app.host.extensions.values.first)
        let task = try #require(try await store.cueBoard().tasks.first?.task)
        try await store.linkCard(task.id, toSession: session.sessionID)
        try await store.updateCard(task.id) { $0.body = "修好登录页 派子代理" }
        try await eventually("开工的第一句读进库") { try await store.sessions(matching: session.sessionID).first?.pendingPrompt != nil }
        let file = try #require(rig.app.host.sessionFiles[session.sessionID])
        session.setState(["kind": "thinking"])
        try file.reply("派了 ui 去跑测试")
        session.sendInfo(["subagents": [Self.ui("running", action: "Run $ swift test")]])
        try await eventually("名册写进库") { try await store.sessions(matching: session.sessionID).first?.subagents.isEmpty == false }
        session.setState(["kind": "delegating"])
        rig.jump(by: StateRecorder.detailInterval)
        try await eventually("等子代理写进库、派活那一轮的回答读到") {
            let record = try await store.sessions(matching: session.sessionID).first
            return record?.state == .known(.delegating) && record?.lastReply == "派了 ui 去跑测试"
        }

        try await say("你好", in: workspace, rig)
        try await rig.message(.cue, containing: "收到：你好")
        let hello = try #require(rig.rounds.last { $0.wake == .message })
        #expect(hello.sent.first?.contains("变化（上次醒来之后）：无") == true, "\(hello.sent)")
        #expect(!rig.rounds.contains { $0.wake.isSessionActivity })

        try await store.recordViewing(device: "phone", sessionIDs: [session.sessionID], cue: false)
        session.sendInfo(["subagents": [Self.ui("done", action: "测试全过")]])
        try file.user("<firecode_master_event>\nui 交回：测试全过\n</firecode_master_event>")
        session.setState(["kind": "thinking"])
        session.setState(["kind": "idle"])
        try await eventually("歇下写进库") { try await store.sessions(matching: session.sessionID).first?.state == .known(.settled) }
        try file.reply("子代理做完：测试全过")
        try await rig.message(.cue, containing: "登录页那边歇下了")
        try await rig.roundDone()
        let woke = rig.rounds.filter { $0.wake.isSessionActivity }
        #expect(woke.count == 1)
        #expect(woke.first?.sent.first?.contains("（最新的回答）：\n      子代理做完：测试全过") == true, "\(woke.map(\.sent))")
        await rig.stop()
    }

    @Test func 在跑的子代理太久没进展_叫醒一次_他那一轮的不报_停下他没接才报() async throws {
        let rig = try await CueHostTests.Rig()
        let store = rig.store
        let project = try #require(try await store.projects().first)
        let task = try await store.createTask("修好登录页 子代理停住", in: project.id)
        try await store.linkCard(task.id, toSession: "remote-1")
        try await store.setTier(.full, of: "remote-1")
        let his = try await store.createTask("修好注册页 他那一轮", in: project.id)
        try await store.linkCard(his.id, toSession: "remote-his")
        try await store.setTier(.full, of: "remote-his")
        let due = rig.clock.now.addingTimeInterval(60)
        let ui = SubagentState(
            name: "ui", role: "工程师", phase: .known(.running), action: "bash · swift test", startedAt: due - 3600,
            progressAt: due - SessionState.stallAfter)
        let reviewer = SubagentState(name: "reviewer", role: "哨兵", phase: .known(.done), startedAt: due - 3600, settledAt: due - 3000, progressAt: due - 3000)
        try await store.recordMacPresence(host: "mac-b") { true }
        let remote = StateRecorder(store: store, hostID: "mac-b")
        let byHim = TurnOpener(delivery: UUID(), cue: false)
        try await store.writeTranscript(SessionTranscript(
            sessionID: "remote-his",
            messages: [ChatMessage(sessionID: "remote-his", entryID: "u1", seq: 1, role: .user, text: "做到底", at: due - 3600, deliveryID: byHim.delivery)],
            recap: Recap(lastPrompt: "做到底")))
        try await remote.update(sessionID: "remote-his", state: .delegating, title: "修好注册页", turnStartedAt: rig.clock.now, turnOpener: byHim, subagents: [ui])
        try await remote.update(sessionID: "remote-1", state: .delegating, title: "修好登录页", subagents: [ui, reviewer])
        try await rig.reconciled()
        rig.jump(to: due)

        try await rig.message(.cue, containing: "子代理那边停住了")
        try await rig.roundDone()
        let woke = rig.rounds.filter { $0.wake.isSessionActivity }
        #expect(woke.count == 1)
        let stalled = try #require(woke.first)
        #expect(stalled.startedAt >= due)
        #expect(stalled.sent.first?.contains("[等子代理 20 分钟没动静] 修好登录页 子代理停住（\(task.id.shortID)）（全权）：ui：bash · swift test") == true, "\(stalled.sent)")
        #expect(stalled.sent.first?.contains("[等子代理 20 分钟没动静] 修好注册页") == false, "\(stalled.sent)")

        try await say("你好", in: Workspace(services: rig.services), rig)
        try await rig.message(.cue, containing: "收到：你好")
        let hello = try #require(rig.rounds.last { $0.wake == .message })
        #expect(hello.sent.first?.contains("变化（上次醒来之后）：无") == true, "\(hello.sent)")

        try await rig.roundDone()
        try await remote.update(sessionID: "remote-his", state: .settled)
        try await rig.answered("remote-his")
        try await rig.reconciled()
        #expect(try await store.sessionsAwaitingReply().map(\.sessionID) == ["remote-his"], "他开的那一轮停下，先归他")
        #expect(rig.rounds.filter { $0.wake.isSessionActivity }.count == 1)
        rig.jump(by: .seconds(15 * 60))
        try await eventually("他一阵没接，轮到 Cue") { rig.rounds.last?.sent.first?.contains("[歇下 · 他开的一轮] 修好注册页") == true }
        await rig.stop()
    }

    @Test func 停住那一轮出错重试也错_会话来回写不再叫醒() async throws {
        let rig = try await CueHostTests.Rig()
        let store = rig.store
        let project = try #require(try await store.projects().first)
        let task = try await store.createTask("修好登录页 子代理停住 先出两次错", in: project.id)
        try await store.linkCard(task.id, toSession: "remote-2")
        try await store.setTier(.full, of: "remote-2")
        let due = rig.clock.now.addingTimeInterval(60)
        let ui = SubagentState(
            name: "ui", role: "工程师", phase: .known(.running), action: "bash · swift test", startedAt: due - 3600,
            progressAt: due - SessionState.stallAfter)
        let remote = try await rig.remoteMac()
        try await remote.update(sessionID: "remote-2", state: .delegating, title: "修好登录页", subagents: [ui])
        rig.jump(to: due)
        try await rig.message(.cue, containing: "bad things happened", skippingBackoff: true)
        #expect(rig.model.errors == 2)

        try await remote.update(sessionID: "remote-2", state: .thinking, title: "修好登录页", subagents: [ui])
        try await remote.update(sessionID: "remote-2", state: .delegating, title: "修好登录页", subagents: [ui])
        let line = try await store.noteCueLine("核对发布结果", source: .you, remindAt: rig.clock.now.addingTimeInterval(60))
        try await rig.reconciled()
        rig.jump(to: try #require(line.remindAt))
        try await rig.message(.cue, containing: "定时到点：\(line.id.uuidString.lowercased()) 核对发布结果")
        #expect(rig.rounds.filter { $0.wake.isSessionActivity }.count == 2)
        #expect(try await rig.count("子代理那边停住了") == 0)
        await rig.stop()
    }

    private func say(_ text: String, in workspace: Workspace, _ rig: CueHostTests.Rig) async throws {
        workspace.cue.draft = ComposerDraft(text: text)
        await workspace.speak(to: .cue, from: Bindable(workspace.cue).draft) { $0.stored }.value
    }

    private static func ui(_ state: String, action: String) -> [String: Any] {
        ["name": "ui", "role": "工程师", "state": state, "action": action, "startedAt": FakeExtension.nowMillis, "settledAt": NSNull(), "model": NSNull()]
    }
}
#endif
