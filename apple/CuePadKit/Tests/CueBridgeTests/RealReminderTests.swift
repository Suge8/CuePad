#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 在跑时说的一句做完手上这一步才读到，不打断：CuePad 的提醒（`SessionLink.remind`）与 Cue 说的（`SendPolicy.cue`）。
extension RealLiveAgentTests {
    @MainActor private struct LongTask {
        let bridge: Bridge, model: FakeModel, id: Session.ID, log: ChangeLog, yours: SessionMessage, store: CueStore
        let ran: @Sendable () -> Bool

        var session: Session? { bridge.session(id: id) }
        /// 问过模型几回。它们还会探一下根地址（`/`），早晚不定，不算
        var asked: Int { model.requests.count { !$0.tools.isEmpty } }

        nonisolated static func has(_ request: FakeRequest, _ mark: String) -> Bool { String(decoding: request.body, as: UTF8.self).contains(mark) }

        /// 问了就放行；`done` 是到了这个状态
        func working(until done: WorkState) async throws -> Bool {
            if let ask = session?.question, let prompt = ask.promptID { try await bridge.answer(.confirmed(true), to: prompt, in: id) }
            return session?.state == done
        }

        func finishes() async throws { try await eventually("做完歇下") { try await working(until: .settled) && log.settles == 1 } }

        func messages() throws -> [ChatMessage]? {
            try session?.sessionFile.map { try History.index(file: $0, agent: session!.agent, from: nil, files: store.files).messages }
        }
    }

    /// 他说的一句正在跑一条几秒的命令；模型读到 `mark` 才答 SEEN
    private func duringALongTask(_ agent: AgentKind, noticing mark: String, _ body: @escaping @MainActor (LongTask) async throws -> Void) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        try await hosted(agent, library.store, library: library.directory) { bridge, model, work, open in
            let id = try await open(), done = work.appending(path: "one.txt").path
            let ran = { @Sendable in FileManager.default.fileExists(atPath: done) }
            let command = "sleep 4; echo ONE > one.txt"
            let step: FakeReply = agent == .codex ? .call("exec_command", ["cmd": command, "yield_time_ms": 20_000]) : Self.shell(agent, command)
            model.on({ !$0.tools.isEmpty && LongTask.has($0, "LONG-TASK") }) { ran() ? .say(LongTask.has($0, mark) ? "SEEN" : "MISSED") : step }
            let yours = SessionMessage(text: "LONG-TASK go", deliveryID: UUID().uuidString)
            let task = LongTask(bridge: bridge, model: model, id: id, log: ChangeLog(bridge), yours: yours, store: library.store, ran: ran)
            try await bridge.send(yours, to: id)
            try await eventually("在跑命令") { try await task.working(until: .tool) }
            try await body(task)
        }
    }

    /// 歇着时提醒不开一轮。对话里不摆出来。
    @Test(arguments: RealAgents.kinds)
    func aReminderReachesTheRunningTurnWithoutStoppingItAndNeverStartsOne(_ agent: AgentKind) async throws {
        try await duringALongTask(agent, noticing: "NOTE-RUNNING") { task in
            try await task.bridge.remind(AgentNote.mark + "NOTE-RUNNING", in: task.id)
            try await task.finishes()
            #expect(task.ran(), "命令没被打断")
            #expect(task.model.requests.contains { !$0.tools.isEmpty && LongTask.has($0, "NOTE-RUNNING") }, "同一轮里读到了提醒")

            let before = task.asked
            try? await task.bridge.remind(AgentNote.mark + "NOTE-IDLE", in: task.id)
            try await Task.sleep(for: .seconds(2))
            #expect(task.asked == before && task.log.settles == 1 && task.session?.state == .settled, "歇着时提醒开了一轮：\(task.log.states)")

            if let messages = try task.messages() {
                #expect(messages.filter { $0.role == .known(.user) }.map(\.text) == ["LONG-TASK go"], "\(messages.map(\.text))")
                #expect(messages.last { $0.role == .known(.pi) }?.tools?.steps == 1, "这一轮的步骤没丢")
            }
        }
    }

    /// Cue 在他开的一轮里说话：命令照样跑完、同一轮里读到、只歇下一次，这一轮还是他开的；对话里认得出那句是 Cue 说的。
    /// Grok 的插话认不出是谁说的，不收，它照做它的。
    @Test(arguments: RealAgents.kinds)
    func whatCueSaysJoinsTheRunningTurnWithoutStoppingIt(_ agent: AgentKind) async throws {
        try await duringALongTask(agent, noticing: "CUE-SAYS") { task in
            let cue = SessionMessage(text: "CUE-SAYS one more thing", deliveryID: UUID().uuidString, policy: .cue)
            if agent == .grok {
                await #expect(throws: BridgeError.rejected(.busy)) { try await task.bridge.send(cue, to: task.id) }
            } else {
                #expect(try await task.bridge.send(cue, to: task.id) == .joined)
            }
            try await task.finishes()
            #expect(task.ran(), "命令没被打断")
            #expect(task.session?.turnOpener == task.yours.opener, "这一轮还是他开的")
            #expect(task.model.requests.contains { !$0.tools.isEmpty && LongTask.has($0, "CUE-SAYS") } == (agent != .grok))
            if let messages = try task.messages() {
                let said = agent == .grok ? [task.yours] : [task.yours, cue]
                #expect(messages.filter { $0.role == .known(.user) }.map(\.text) == said.map(\.text), "\(messages.map(\.text))")
                #expect(messages.filter { $0.role == .known(.user) }.compactMap(\.deliveryID?.uuidString) == said.compactMap(\.deliveryID))
                #expect(messages.last { $0.role == .known(.pi) }?.text == (agent == .grok ? "MISSED" : "SEEN"))
            }

            // 歇着的由它开新一轮
            #expect(try await task.bridge.send(SessionMessage(text: "LONG-TASK again", deliveryID: UUID().uuidString, policy: .cue), to: task.id) == .opened)
            try await eventually("Cue 开的一轮答完") { task.log.settles == 2 && task.session?.state == .settled }
            #expect(task.session?.turnOpener?.cue == true)
        }
    }

    enum CutIn: CaseIterable { case stops, says, stopsAndSays }

    /// Cue 的话并进去、还没读到，他就停下这一轮、另说了一句，或刚按停止就说：不丢也不重，停下的不因它又开一轮；他开的下一轮读到它。
    @Test(arguments: RealAgents.kinds.filter { $0 != .grok }, CutIn.allCases)
    func whatCueSaidBeforeYouCutInIsReadInYourNextTurn(_ agent: AgentKind, _ cutIn: CutIn) async throws {
        try await duringALongTask(agent, noticing: "CUE-SAYS") { task in
            let cue = SessionMessage(text: "CUE-SAYS one more thing", deliveryID: UUID().uuidString, policy: .cue)
            #expect(try await task.bridge.send(cue, to: task.id) == .joined)
            let stop = cutIn == .stopsAndSays ? Task { try await task.bridge.abort(task.id) } : nil
            if stop != nil { try await Task.sleep(for: .milliseconds(2)) }
            if cutIn == .stops {
                try await task.bridge.abort(task.id)
                try await eventually("停下了") { task.session?.state == .settled }
                let before = task.asked
                try await Task.sleep(for: .seconds(2))
                #expect(task.asked == before && task.session?.state == .settled, "停下之后又开了一轮：\(task.log.states)")
                if let file = task.session?.sessionFile {
                    #expect(try String(contentsOf: file, encoding: .utf8).contains(cue.text), "没落进会话文件，CuePad 一退就丢")
                }
            }
            let next = SessionMessage(text: "LONG-TASK again", deliveryID: UUID().uuidString)
            try await task.bridge.send(next, to: task.id)
            try await stop?.value
            try await eventually("读到了 Cue 的话、歇下") {
                try await task.working(until: .settled) && task.model.requests.contains { !$0.tools.isEmpty && LongTask.has($0, "CUE-SAYS") }
            }
            #expect(task.session?.turnOpener == next.opener, "这一轮是他开的")
            if let messages = try task.messages() {
                let said = messages.filter { $0.role == .known(.user) }.compactMap(\.deliveryID?.uuidString)
                #expect(said.sorted() == [task.yours, cue, next].compactMap(\.deliveryID).sorted())
            }
        }
    }
}
#endif
