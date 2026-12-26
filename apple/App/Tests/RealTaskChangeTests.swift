#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 任务开工后又改了内容：做它的会话收到一次提醒、自己用 cuepad 读到新的；停着的不叫醒，下次说话时带上。真 Pi、假模型。
@Suite(.releasesLibraries, .pinnedPi, .timeLimit(.minutes(4)))
struct RealTaskChangeTests {
    private struct Work {
        let rig: HistoryRulesTests.Rig
        let session: String
        let task: UUID
        /// 模型停着的那一步：放行了才往下做
        let hold: FakeGate

        /// 交给模型的请求里最新一次带着几条提醒
        var notes: Int { rig.model.requests.last { !$0.isTitle }.map { String(decoding: $0.body, as: UTF8.self).components(separatedBy: "内容改了").count - 1 } ?? 0 }
        func rewrite(_ rest: String) async throws { try await rig.store.updateCard(task) { $0.rest = rest } }
        func settled() async throws { try await eventually("歇下") { try await rig.store.sessionState(session)?.state == .known(.settled) } }
    }

    /// 任务「修登录 / 按钮蓝色」已开工：模型跑过一条命令，停在下一步。看见提醒就照里面的命令去读，读到的说出来。
    private func started() async throws -> Work {
        let rig = try await HistoryRulesTests.Rig()
        let project = try await rig.store.createProject(name: "Work", color: "blue")
        try await rig.store.setDirectory(rig.cwd.path, for: project.id)
        try await rig.store.recordMacAgents(host: TestApp.hostID, name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
        let task = try await rig.store.createTask("修登录\n按钮蓝色", in: project.id).id
        let hold = FakeGate(), library = rig.services.location.directory.path
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path
        rig.model.on({ !$0.isTitle }) { request in
            let body = String(decoding: request.body, as: UTF8.self)
            guard let id = body.firstMatch(of: /card show ([0-9a-f\-]{36})/)?.output.1 else {
                return body.contains("WORKING-ON-IT") ? .held(hold, then: .say("DONE")) : .call("bash", ["command": "echo WORKING-ON-IT"])
            }
            if let read = request.results.last(where: { $0.contains("修登录") }) { return .say("READ \(read)") }
            return .call("bash", ["command": "CUEPAD_LIBRARY_DIR='\(library)' '\(helper)' card show \(id)"])
        }
        _ = try await rig.store.startLeaf(task, host: TestApp.hostID)
        try await hold.reached()
        let session = try #require(try await rig.store.card(task)?.piSessionID)
        return Work(rig: rig, session: session, task: task, hold: hold)
    }

    @Test func 正在做时连改三次_不打断_只提醒一次_自己读到新的_读过又改才再提醒() async throws {
        let work = try await started()
        defer { work.rig.shutdown() }
        for color in ["绿色", "红色", "紫色"] { try await work.rewrite("按钮\(color)") }
        try await Task.sleep(for: .seconds(CueStore.editingPause + 2))
        work.hold.open()
        try await eventually("读到新的") { try await work.rig.replies(of: work.session).last?.contains("按钮紫色") == true }
        #expect(work.notes == 1, "提醒了 \(work.notes) 次")
        try await work.settled()
        let said = try await work.rig.store.chatMessages(of: work.session).filter { $0.role == .known(.user) }.map(\.text)
        #expect(said == ["修登录\n按钮蓝色"], "对话里不多出话，也没重发整段：\(said)")
        #expect(try await work.rig.store.claimTaskChange(of: work.session).cards.isEmpty, "读过最新的，不欠")
        try await work.rewrite("按钮黑色")
        #expect(try await work.rig.store.claimTaskChange(of: work.session).cards == [work.task], "读过之后又改了")
    }

    @Test func 停着时改了不叫醒_下次说话时带上() async throws {
        let work = try await started()
        defer { work.rig.shutdown() }
        work.hold.open()
        try await work.settled()
        let requests = work.rig.model.requests.count
        try await work.rewrite("按钮绿色")
        try await Task.sleep(for: .seconds(CueStore.editingPause + 2))
        #expect(work.rig.model.requests.count == requests, "停着的会话被叫醒了")

        Workspace(services: work.rig.services).send("GO-ON 接着做", to: AgentTarget(session: work.session))
        try await eventually("读到新的") { try await work.rig.replies(of: work.session).last?.contains("按钮绿色") == true }
        #expect(work.notes == 1, "提醒了 \(work.notes) 次")
        try await work.settled()
        let said = try await work.rig.store.chatMessages(of: work.session).last { $0.role == .known(.user) }?.text
        #expect(said == "GO-ON 接着做", "对话里只有他的原话")
    }
}
#endif
