#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// dsh 的目标（`/goal`）：它自己一轮接一轮往下做，说了话、按了停止、按了别的命令时怎么办，算谁开的。
extension RealDshTests {
    enum GoalCut: CaseIterable { case spokenAtOnce, spokenWhileItWaits, stoppedWhileItWaits }

    /// 目标自己一轮接一轮往下做。刚定下、还没开始时说了别的，歇在两轮之间等子代理时说了话、按了停止：都到此为止，不再开下一轮。
    /// 停下之后让它接着做，照样开始（曾一直显示在思考，却没有动静）
    @Test(arguments: GoalCut.allCases) func aGoalGoesNoFurtherOnceYouSpeakOrStop(_ cut: GoalCut) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-goal-cut"), pid = try #require(rig.bridge.session(id: id)).pid, child = rig.fake.gate()
            defer { child.openForever(); _ = kill(pid, SIGCONT) }
            @MainActor func answered(_ words: String) -> Bool { rig.bridge.session(id: id).map { rig.replies($0).last?.contains(words) } == true }
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), .say("waiting"))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            rig.fake.on("AND-THIS", .say("THIS-TOO"))
            if cut == .spokenAtOnce {
                try #require(kill(pid, SIGSTOP) == 0)
                let goal = Task { try await rig.say("/goal HAND-IT-OUT", to: id) }, saying = Task { try await rig.say("AND-THIS", to: id) }
                await quietPeriod(.milliseconds(150))
                try #require(kill(pid, SIGCONT) == 0)
                try await goal.value
                try await saying.value
            } else {
                try await rig.say("/goal HAND-IT-OUT", to: id)
                try await eventually("这一轮说完了，在等子代理") { child.waiting == 1 && answered("waiting") }
                if cut == .stoppedWhileItWaits { try await rig.bridge.abort(id) } else { try await rig.say("AND-THIS", to: id) }
            }
            if cut != .stoppedWhileItWaits { try await eventually("答了这句") { answered("THIS-TOO") } }
            child.openForever()
            if cut == .spokenWhileItWaits { try await rig.settled(id, replying: "CHILD-REPORT") }
            await quietPeriod(.milliseconds(500))
            @MainActor func rounds() -> Set<String> { Set(rig.asks.flatMap { $0.prompt.matches(of: /Round: (\d+)\//).map { String($0.output.1) } }) }
            #expect(rounds() == (cut == .spokenAtOnce ? [] : ["1"]) && rig.bridge.session(id: id)?.state == .settled)
            guard cut == .stoppedWhileItWaits else { return }
            try await rig.say("/goal resume", to: id)
            try await eventually("下一轮开始了") { rounds().contains("2") }
        }
    }

    /// 目标的第一步还没迈（上下文快满时先压缩），他又按了别的命令：目标到此为止，不翻出来接着做，也不把这一轮记到那条命令头上；
    /// 睡过一觉再说话也一样（曾把停掉的那一轮又交给它，dsh 不认、退回来、再交，一直空转，这句永远没人答）
    @Test func aGoalYouCutShortStaysCut() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-goal-short")
            let session = try #require(rig.bridge.session(id: id)), goal = TurnOpener(delivery: UUID(), cue: true)
            try await rig.bridge.command("/goal KEEP-AT-IT", opener: goal, in: id)
            try await eventually("算目标开的") { rig.bridge.session(id: id)?.turnOpener == goal }
            try await rig.bridge.command("/plan off", opener: TurnOpener(delivery: UUID(), cue: false), in: id)
            try rig.release("step")
            await quietPeriod(.milliseconds(300))
            #expect(rig.asks.isEmpty && rig.bridge.session(id: id)?.state == .settled && rig.bridge.session(id: id)?.turnOpener == goal)
            try await rig.bridge.end(id)
            id = try await rig.reopen(session)
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")

            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            try await rig.bridge.command("/goal resume", opener: goal, in: id)
            try await eventually("又算目标开的") { rig.bridge.session(id: id)?.turnOpener == goal }
            try await rig.say("ONCE-MORE", to: id)
            try rig.release("step")
            try await rig.settled(id, replying: "ONCE-MORE")
            #expect(rig.asks.count == 2 && !rig.asks.contains { $0.prompt.contains("<goal_round>") })
            #expect(try !rig.recorded(id, [#"{"kind":"blocked"}"#]), "停掉的那一轮没再交给它")
        }
    }

    /// 它还没读到就出错了、被他停下、退出了 CuePad、进程没了，他接着定了目标：和目标一起看，先来的在前，图也在（曾先单独做旧的那句，还不知道新目标；
    /// 曾把停掉的留到目标做完才冒出来）
    @Test(arguments: Unread.allCases) func aGoalTakesUpWhatItHadNotRead(_ how: Unread) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-goal-takes-up")
            let session = try #require(rig.bridge.session(id: id)), working = rig.fake.gate(), broken = rig.work.appending(path: "step-fails")
            defer { working.openForever() }
            rig.fake.on("<goal_round>", .held(working, then: .say("LATE")))
            try await rig.bridge.send(SessionMessage(text: "DO-IT", images: [MessageImage(mimeType: "image/png", data: redPNG)]), to: id)
            try await rig.bridge.remind("TASK-CHANGED", in: id)
            switch how {
            case .failed:
                try Data().write(to: broken)
                try await eventually("出错了") { rig.bridge.session(id: id)?.errorMessage != nil }
                try FileManager.default.removeItem(at: broken)
            case .stopped: try await rig.bridge.abort(id)
            case .quit:
                await rig.runtime.stop()()
                try rig.runtime.start()
            case .killed: try #require(kill(session.pid, SIGKILL) == 0)
            }
            if how == .quit || how == .killed { id = try await rig.reopen(session) }
            try rig.release("step")
            try await rig.say("/goal KEEP-AT-IT", to: id)
            try await working.reached()
            let asked = try #require(rig.asks.first)
            #expect(rig.asks.count == 1 && asked.said.joined().contains(/DO-IT[\s\S]*TASK-CHANGED[\s\S]*KEEP-AT-IT/) && asked.images.count == 1, "\(rig.asks.map { $0.said.joined().suffix(300) })")
        }
    }

    /// 他说的一句（带着图）、任务改了的提醒它还没读到，他又定了目标，而派出的子代理还在干，dsh 等它交回才开始目标：这些也等到那时和目标一起看，
    /// 不跟着子代理交回的结果先交给它（曾这样，它还不知道新目标就照旧的做了）
    @Test func whatItHadNotReadWaitsForTheGoal() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-waits-for-goal"), child = rig.fake.gate(), working = rig.fake.gate()
            defer { for gate in [child, working] { gate.openForever() } }
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), .say("waiting"))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            rig.fake.on("CHILD-REPORT", .say("NOTED"))
            rig.fake.on("<goal_round>", .held(working, then: .say("LATE")))
            try rig.release("step")
            try await rig.say("HAND-IT-OUT", to: id)
            try await eventually("说完了，在等子代理") { child.waiting == 1 && rig.bridge.session(id: id).map { rig.replies($0).last == "waiting" } == true }
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            try await rig.bridge.send(SessionMessage(text: "DO-IT", images: [MessageImage(mimeType: "image/png", data: redPNG)]), to: id)
            try await rig.bridge.remind("TASK-CHANGED", in: id)
            try await rig.say("/goal KEEP-AT-IT", to: id)
            let before = rig.asks.count
            try rig.release("step")
            child.openForever()
            try await working.reached()
            let asked = Array(rig.asks.dropFirst(before)), said = asked.map { $0.said.joined() }
            #expect(asked.count == 2 && said.first?.contains("DO-IT") == false && said.last?.contains(/DO-IT[\s\S]*TASK-CHANGED[\s\S]*KEEP-AT-IT/) == true, "\(said.map { $0.suffix(300) })")
            #expect(asked.last?.images.count == 1)
        }
    }

    /// 目标的头一轮它还没读到就出错了、进程没了，他让它接着做：照样开始（曾和作废的那一轮排在一起，先取到作废的，dsh 就把目标又暂停了）
    @Test(arguments: [Unread.failed, .killed]) func aGoalCutShortBeforeItBeganCanGoOn(_ how: Unread) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-goal-goes-on")
            let session = try #require(rig.bridge.session(id: id)), working = rig.fake.gate(), broken = rig.work.appending(path: "step-fails")
            defer { working.openForever() }
            rig.fake.on("<goal_round>", .held(working, then: .say("LATE")))
            try await rig.say("/goal KEEP-AT-IT", to: id)
            try await eventually("取走了头一轮，还没读") { try rig.recorded(id, ["<goal_round>", "\"turn/start\""]) }
            if how == .killed {
                try #require(kill(session.pid, SIGKILL) == 0)
                id = try await rig.reopen(session)
            } else {
                try Data().write(to: broken)
                try await eventually("出错了") { rig.bridge.session(id: id)?.errorMessage != nil }
                try FileManager.default.removeItem(at: broken)
            }
            try rig.release("step")
            try await rig.say("/goal resume", to: id)
            try await working.reached()
            #expect(rig.asks.count == 1 && rig.bridge.session(id: id)?.state.isWorking == true)
        }
    }

    /// 他停掉的一句要等他再让它干活。后台命令做完它醒来，这时任务又改了、插进一句提醒，它自己定了目标往下做：不带上停掉的那句
    /// （曾当成是他定的目标，把停掉的又交给了它）
    @Test func aGoalItSetsItselfLeavesOutWhatYouStopped() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-own-goal"), noticing = rig.fake.gate(), working = rig.fake.gate()
            defer { for gate in [noticing, working] { gate.openForever() } }
            rig.fake.on("START-JOB", .call("bash", ["command": "until [ -e job-released ]; do sleep 0.02; done", "description": "job", "run_in_background": true]), .say("waiting"))
            rig.fake.on("[status: completed", .held(noticing, then: .say("NOTED")))
            rig.fake.on("TASK-CHANGED", .call("create_goal", ["objective": "BY-ITSELF"]), .say("GOAL-SET"))
            rig.fake.on("<goal_round>", .held(working, then: .say("LATE")))
            try rig.release("step")
            try await rig.say("START-JOB", to: id)
            try await rig.settled(id, replying: "waiting")
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            try await rig.say("STOPPED-THIS", to: id)
            try await rig.bridge.abort(id)
            try rig.release("step")
            try rig.release("job")
            try await noticing.reached()
            try await rig.bridge.remind("TASK-CHANGED", in: id)
            noticing.openForever()
            try await working.reached()
            #expect(rig.asks.last?.said.joined().contains("STOPPED-THIS") == false)
        }
    }

    /// 目标头一步还没读到就出错了，后台命令这才做完：通知照样有人看（曾先取到作废的那一轮，白醒一次，结果没人看）
    @Test func aFailedGoalDoesNotHideWhatFinishesNext() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-goal-failed"), broken = rig.work.appending(path: "step-fails")
            rig.fake.on("START-JOB", .call("bash", ["command": "until [ -e job-released ]; do sleep 0.02; done", "description": "job", "run_in_background": true]), .say("waiting"))
            rig.fake.on("[status: completed", .say("NOTED"))
            try rig.release("step")
            try await rig.say("START-JOB", to: id)
            try await rig.settled(id, replying: "waiting")
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            try await rig.say("/goal KEEP-AT-IT", to: id)
            try await eventually("目标的头一轮排进来了") { try rig.recorded(id, ["<goal_round>"]) }
            try Data().write(to: broken)
            try await eventually("出错了") { rig.bridge.session(id: id)?.errorMessage != nil }
            try FileManager.default.removeItem(at: broken)
            try rig.release("step")
            try rig.release("job")
            try await rig.settled(id, replying: "NOTED")
            #expect(!rig.asks.contains { $0.prompt.contains("<goal_round>") }, "出错了的目标不自己接着做")
        }
    }

    /// Cue 派的两个子代理还在干时他定了目标，目标等着它们。第一个交回了，看它的结果还是 Cue 那句的活，但目标等着，Cue 插不进来。这时按停止，
    /// 目标没做过，还算 Cue 那句开的（曾一定下、曾看了一份结果就算目标开的）；都交回了，目标开始做，就算它开的
    @Test(arguments: [true, false]) func aGoalOpensTheTurnOnceItStarts(_ stops: Bool) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-goal-waits"), first = rig.fake.gate(), second = rig.fake.gate(), working = rig.fake.gate()
            defer { for gate in [first, second, working] { gate.openForever() } }
            let cue = UUID(), goal = TurnOpener(delivery: UUID(), cue: false)
            @MainActor func replied(_ words: String) -> Bool { rig.bridge.session(id: id).map { rig.replies($0).last == words } == true }
            rig.fake.on("HAND-IT-OUT", .calls(["CHILD-A", "CHILD-B"].map { .call("subagent", ["description": "Check", "prompt": $0]) }), .say("waiting"))
            rig.fake.on("CHILD-A", .held(first, then: .say("REPORT-A")))
            rig.fake.on("CHILD-B", .held(second, then: .say("REPORT-B")))
            for report in ["A", "B"] { rig.fake.on("REPORT-\(report)", .say("NOTED-\(report)")) }
            rig.fake.on("<goal_round>", .held(working, then: .say("still going")))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT", deliveryID: cue.uuidString, policy: .cue), to: id)
            try await eventually("说完了，在等子代理") { first.waiting == 1 && second.waiting == 1 && replied("waiting") }
            try await rig.bridge.command("/goal KEEP-AT-IT", opener: goal, in: id)
            first.openForever()
            try await eventually("看过第一份结果了") { replied("NOTED-A") }
            #expect(rig.bridge.session(id: id)?.turnOpener?.delivery == cue && rig.bridge.session(id: id)?.state.isWorking == true)
            await #expect(throws: BridgeError.rejected(.userTurn)) { try await rig.bridge.send(SessionMessage(text: "CUE-CUTS-IN", deliveryID: UUID().uuidString, policy: .cue), to: id) }
            if stops {
                try await rig.bridge.abort(id)
                #expect(rig.bridge.session(id: id)?.turnOpener?.delivery == cue && !rig.asks.contains { $0.prompt.contains("<goal_round>") })
            } else {
                second.openForever()
                try await working.reached()
                try await eventually("算目标开的") { rig.bridge.session(id: id)?.turnOpener == goal }
            }
        }
    }
}
#endif
