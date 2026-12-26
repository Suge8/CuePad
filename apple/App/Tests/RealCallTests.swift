#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 他在话里点名（`@Pi`），做这句话的会话照随那句话来的命令去叫，叫来的开一条新会话、回答在同一轮里读回。真 Pi、假模型。
@Suite(.releasesLibraries, .pinnedPi, .timeLimit(.minutes(4)))
struct RealCallTests {
    private func rig() async throws -> (rig: HistoryRulesTests.Rig, caller: String) {
        let rig = try await HistoryRulesTests.Rig()
        let project = try await rig.store.createProject(name: "Work", color: "blue")
        try await rig.store.setDirectory(rig.cwd.path, for: project.id)
        try await rig.store.recordMacAgents(host: TestApp.hostID, name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
        let id = try await rig.host.open(in: rig.cwd, launchToken: "caller", name: nil, model: nil, thinking: nil)
        let caller = try #require(rig.bridge.session(id: id)).sessionID
        try await eventually("会话有了自己的任务") { try await rig.store.sessionOwners([caller])[caller] != nil }
        return (rig, caller)
    }

    /// 模型照说明里的命令去叫，把读到的说出来
    private func calls(_ rig: HistoryRulesTests.Rig, on start: String, saying text: String) {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path
        let library = rig.services.location.directory.path
        rig.model.on({ !$0.isTitle && $0.prompt.contains(start) }) { request in
            guard request.step == 0 else { return .say(request.results.last ?? "NO RESULT") }
            guard let ticket = request.prompt.firstMatch(of: /call ([0-9a-f\-]{36}) Pi/)?.output.1 else { return .say("NO TICKET") }
            return .call("bash", ["command": "CUEPAD_LIBRARY_DIR='\(library)' '\(helper)' call \(ticket) Pi '\(text)'"])
        }
    }

    private func firstWords(of session: String, _ rig: HistoryRulesTests.Rig) -> String {
        SessionName.display(name: nil, firstMessage: rig.bridge.session(sessionID: session)?.firstMessage)
    }

    @Test func 点了名就叫得来_回答在同一轮读回_不多出任务_再叫接着原来那条_随任务一起休眠() async throws {
        let (rig, caller) = try await rig()
        defer { rig.shutdown() }
        calls(rig, on: "FIRST", saying: "LOOK-ONE")
        calls(rig, on: "SECOND", saying: "LOOK-TWO")
        calls(rig, on: "NESTED", saying: "LOOK-DEEPER")
        rig.model.on({ $0.prompt.hasPrefix("LOOK-ONE\n") }) { _ in .say("FOUND-ONE") }
        rig.model.on({ $0.prompt.hasPrefix("LOOK-TWO\n") }) { _ in .say("FOUND-TWO") }

        Workspace(services: rig.services).send("FIRST 写完让 @pi 看一遍", to: AgentTarget(session: caller))
        try await eventually("同一轮里读到回答") { try await rig.replies(of: caller).last?.contains("FOUND-ONE") == true }
        let said = try await rig.store.chatMessages(of: caller).filter { $0.role == .known(.user) }.map(\.text)
        #expect(said == ["FIRST 写完让 @pi 看一遍"], "对话里只有他的原话：\(said)")

        let helper = try #require(try await rig.store.helpers(of: caller).first)
        #expect(helper.folder == (try await rig.store.sessionState(caller))?.folder)
        #expect(!helper.isUnread(nil, at: .now), "交回给叫它的那条的，不算他的新回复")
        #expect([firstWords(of: caller, rig), firstWords(of: helper.sessionID, rig)] == ["FIRST 写完让 @pi 看一遍", "LOOK-ONE"], "没起名时会话名取的第一句，是说的原话")
        let owners = try await rig.store.sessionOwners([caller, helper.sessionID])
        #expect(owners[helper.sessionID]?.task.id == owners[caller]?.task.id, "归在同一件任务")
        #expect(try await rig.store.cueBoard().inProgress.count == 1, "不多出任务")

        try await eventually("这一轮答完") { try await rig.store.sessionState(caller)?.state == .known(.settled) }
        Workspace(services: rig.services).send("SECOND @Pi 再看看", to: AgentTarget(session: caller))
        try await eventually("再叫也读到回答") { try await rig.replies(of: caller).last?.contains("FOUND-TWO") == true }
        #expect(try await rig.replies(of: helper.sessionID) == ["FOUND-ONE", "FOUND-TWO"], "接着原来那条")
        #expect(try await rig.store.helpers(of: caller).count == 1)

        Workspace(services: rig.services).send("NESTED 让 @Pi 也看看", to: AgentTarget(session: helper.sessionID))
        try await eventually("叫来的那条手里没有号") { try await rig.replies(of: helper.sessionID).last == "NO TICKET" }
        let nested = try #require(try await rig.store.deliveryRequests(toSession: helper.sessionID).first { $0.content.contains("NESTED") })
        await #expect(throws: CallRefusal.helping) { try await rig.store.call(.pi, saying: "看看", ticket: nested.id) }

        try await eventually("都歇下了") {
            try await [caller, helper.sessionID].asyncAllSatisfy { try await rig.store.sessionState($0)?.state == .known(.settled) }
        }
        try await rig.store.completeTask(try #require(owners[caller]).task.id)
        try await eventually("两条一起休眠") {
            try await [caller, helper.sessionID].asyncAllSatisfy { try await rig.store.sessionState($0)?.state == .known(.ended) }
        }
    }

    @Test func 他在叫来的那条做到一半时说一句_交回的是接着那句做完的回答() async throws {
        let (rig, caller) = try await rig()
        defer { rig.shutdown() }
        calls(rig, on: "FIRST", saying: "LOOK-SLOW")
        let gate = FakeGate()
        rig.model.on({ $0.prompt.hasPrefix("LOOK-SLOW\n") }) { _ in .stream(["HALF-WAY"], until: gate) }
        rig.model.on({ $0.prompt.hasPrefix("ALSO") }) { _ in .say("FOUND-BOTH") }

        Workspace(services: rig.services).send("FIRST @Pi 看一遍", to: AgentTarget(session: caller))
        try await eventually("叫来的说到一半") { rig.bridge.slots.contains { $0.draft?.text.contains("HALF-WAY") == true } }
        let helper = try #require(try await rig.store.helpers(of: caller).first)
        Workspace(services: rig.services).send("ALSO 顺便看看重试", to: AgentTarget(session: helper.sessionID))
        try await eventually("同一轮里读到回答") { try await rig.replies(of: caller).last?.contains("FOUND-BOTH") == true }
        let answer = try #require(try await rig.replies(of: caller).last)
        #expect(!answer.contains("HALF-WAY"), "\(answer)")
        let call = try #require(try await rig.store.calls(by: caller).first)
        #expect(call.answer.stage == .answered && call.answer.reply == "FOUND-BOTH", "\(call.answer)")
    }

    /// 停的时候帮手在哪一步：还没开出来、正说着话、在跑工具。
    nonisolated enum Moment: CaseIterable { case opening, speaking, running }

    @Test(arguments: Moment.allCases)
    func 停下叫人的那条_帮手也停下_之后另聊或休眠_那一次一直写着被中断(at moment: Moment) async throws {
        let (rig, caller) = try await rig()
        defer { rig.shutdown() }
        calls(rig, on: "FIRST", saying: "LOOK-SLOW")
        let gate = FakeGate()
        rig.model.on({ $0.prompt.hasPrefix("LOOK-SLOW\n") }) { request in
            if moment == .speaking { return .stream(["HALF-WAY"], until: gate) }
            return request.step == 0 ? .call("bash", ["command": "sleep 100"]) : .say("LATE")
        }
        rig.model.on({ $0.prompt.hasPrefix("OTHER") }) { _ in .say("UNRELATED") }

        Workspace(services: rig.services).send("FIRST @Pi 看一遍", to: AgentTarget(session: caller))
        switch moment {
        case .opening: try await eventually("叫了") { try await rig.store.deliveryRequests().contains { $0.asker == caller } }
        case .speaking: try await eventually("说到一半") { rig.bridge.slots.contains { $0.draft?.text.contains("HALF-WAY") == true } }
        case .running:
            try await eventually("叫来的在做") { try await rig.store.helpers(of: caller).first?.state == .known(.tool) }
            let ticket = try #require(try await rig.store.sessionState(caller)?.turnOpener?.delivery)
            await #expect(throws: CallRefusal.notMentioned(.codex)) { try await rig.store.call(.codex, saying: "看看", ticket: ticket) }
            await #expect(throws: CallRefusal.busy(.pi)) { try await rig.store.call(.pi, saying: "再看看", ticket: ticket) }
            await #expect(throws: CallRefusal.unknownTicket) { try await rig.store.call(.pi, saying: "看看", ticket: UUID()) }
        }

        try await stop(caller, rig)
        try await eventually("两条都停下，叫的那一次写着被中断") {
            let states = try await [rig.store.sessionState(caller)?.state] + rig.store.helpers(of: caller).map(\.state)
            let call = try await rig.store.calls(by: caller).first
            return states.allSatisfy { $0 == .known(.settled) } && call?.answer.stage == .interrupted
        }
        try await Task.sleep(for: .seconds(1))
        #expect(try await rig.store.helpers(of: caller).allSatisfy { $0.state == .known(.settled) }, "停下之后又做起来了")

        guard let helper = try await rig.store.helpers(of: caller).first else { return }
        Workspace(services: rig.services).send("OTHER 你是什么模型", to: AgentTarget(session: helper.sessionID))
        try await eventually("另聊答完") { try await rig.replies(of: helper.sessionID).last == "UNRELATED" }
        #expect(try await rig.store.calls(by: caller).first?.answer.stage == .interrupted, "把另聊的当成了那一次的回答")
        try await rig.store.completeTask(try #require(try await rig.store.sessionOwners([caller])[caller]).task.id)
        try await eventually("休眠") { try await rig.store.sessionState(helper.sessionID)?.state == .known(.ended) }
        #expect(try await rig.store.calls(by: caller).first?.answer.stage == .interrupted)
    }

    @Test func 他刚对帮手说了一句就停下叫人的_他那句照做() async throws {
        let (rig, caller) = try await rig()
        defer { rig.shutdown() }
        calls(rig, on: "FIRST", saying: "LOOK-SLOW")
        rig.model.on({ $0.prompt.hasPrefix("LOOK-SLOW\n") }) { $0.step == 0 ? .call("bash", ["command": "sleep 100"]) : .say("LATE") }
        rig.model.on({ $0.prompt.hasPrefix("ALSO") }) { $0.step == 0 ? .call("bash", ["command": "sleep 3"]) : .say("FOUND-ALSO") }

        Workspace(services: rig.services).send("FIRST @Pi 看一遍", to: AgentTarget(session: caller))
        try await eventually("叫来的在做") { try await rig.store.helpers(of: caller).first?.state == .known(.tool) }
        let helper = try #require(try await rig.store.helpers(of: caller).first)
        _ = try await rig.store.requestDelivery("ALSO 别管那个了，讲讲重试", to: helper.target, on: helper.hostID)
        try await stop(caller, rig)
        try await eventually("他那句答完") { try await rig.replies(of: helper.sessionID).last == "FOUND-ALSO" }
        #expect(try await rig.store.calls(by: caller).first?.answer.stage == .interrupted)
    }

    private func stop(_ session: String, _ rig: HistoryRulesTests.Rig) async throws {
        let state = try #require(try await rig.store.sessionState(session))
        _ = try await rig.store.requestStop(of: state.target, on: state.hostID)
    }
}

private extension Array {
    func asyncAllSatisfy(_ check: (Element) async throws -> Bool) async rethrows -> Bool {
        for element in self where try await !check(element) { return false }
        return true
    }
}
#endif
