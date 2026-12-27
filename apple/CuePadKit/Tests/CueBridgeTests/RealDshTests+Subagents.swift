#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// dsh 派出的子代理：主会话歇下、被插话、被停下时，它们怎么办。
extension RealDshTests {
    /// 它在等派出的子代理时：说一句先答这句，子代理接着干；停止连子代理一起停（曾照跑，做完叫醒主会话接着干，而会话显示已停）
    @Test(arguments: ["/goal HAND-IT-OUT", "/plan HAND-IT-OUT", "HAND-IT-OUT"]) func speakingLeavesItsAgentsWorking_StoppingStopsThemToo(_ line: String) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-agents"), children = rig.fake.gate()
            defer { children.openForever() }
            @MainActor func session() -> Session? { rig.bridge.session(id: id) }
            rig.fake.on("HAND-IT-OUT", times: 1, .calls((1...3).map { .call("subagent", ["description": "Check", "prompt": "CHILD-\($0)"]) }))
            rig.fake.on("CHILD-", .held(children, then: .say("child done")))
            // 收子代理时 dsh 给主会话留的话：模型听到就会又派一个
            rig.fake.on("was stopped before it finished", .call("subagent", ["description": "Retry", "prompt": "RETRY"]))
            let log = ChangeLog(rig.bridge)
            try await rig.say(line, to: id)
            try await eventually("主会话说完了，三个子代理都在干") { children.waiting == 3 && session().map { !rig.replies($0).isEmpty } == true }
            await quietPeriod(.milliseconds(300))
            #expect(session()?.state.isWorking == true && log.settles == 0, "还没做完：\(log.states)")

            let first = rig.fake.gate()
            defer { first.openForever() }
            rig.fake.on("MEANWHILE", times: 1, .held(first, then: .say("LATE")))
            try await rig.bridge.send(SessionMessage(text: "MEANWHILE"), to: id)
            try await first.reached()
            try await rig.bridge.send(SessionMessage(text: "AND-THIS"), to: id)
            try await eventually("先答了这句") { session().map { rig.replies($0).last?.contains("AND-THIS") } == true }
            #expect(children.waiting == 3 && session()?.state.isWorking == true)

            let asked = rig.asks.count
            try await rig.bridge.abort(id)
            #expect(children.waiting == 0 && rig.asks.count == asked && session()?.state == .settled, "停下报成时子代理都停了，没有谁再问过模型")
            let said = try rig.messages(try #require(session())).map(\.text)
            #expect(said.count { $0 == ChatNotice.stopped.rawValue } == 1, "停下的只有被插话的那一轮，按停止时主会话歇着：\(said)")

            rig.fake.on("SEND-ANOTHER", times: 1, .call("subagent", ["description": "Check", "prompt": "NEW-KID"]))
            rig.fake.on("NEW-KID", .say("KID-REPORT"))
            try await rig.bridge.send(SessionMessage(text: "SEND-ANOTHER"), to: id)
            try await rig.settled(id, replying: "KID-REPORT")
            #expect(!rig.fake.requests.contains { $0.prompt.contains("was stopped before it finished") || $0.prompt.contains("RETRY") }, "停下的话没混进下一句")
        }
    }

    /// 他说了一句又改成停止，它手上的命令、子代理都要收拾一会儿才停，另一个子代理恰好这时做完：谁都不再请求模型（曾被它叫醒，停止一直等着），
    /// 停止报成时子代理都退了；没停完时连说的两句，停完一句不少地交给它，停掉的那句不跟着
    @Test func stoppingWhileItWindsDownStopsEveryone_WhatYouSayMeanwhileIsAnsweredAfterwards() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-winding-down"), quick = rig.fake.gate()
            defer { quick.openForever() }
            let children: [FakeReply] = ["QUICK-ONE", "LONG-ONE"].map { .call("subagent", ["description": "Check", "prompt": $0]) }
            rig.fake.on("HAND-IT-OUT", .calls(children), rig.slow("main"))
            rig.fake.on("QUICK-ONE", .held(quick, then: .say("quick done")))
            rig.fake.on("LONG-ONE", rig.slow("child"))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT"), to: id)
            try await eventually("都在干") { quick.waiting == 1 && rig.has("main-began") && rig.has("child-began") }

            let asked = rig.asks.count
            let changing = Task { try await rig.bridge.send(SessionMessage(text: "CHANGED-MY-MIND"), to: id) }
            try await eventually("它手上的命令在收拾") { rig.has("main-ending") }
            quick.openForever()
            let stopping = Task {
                try await rig.bridge.abort(id)
                #expect(rig.has("main-ended") && rig.has("child-ended"), "停止报成时都停了")
            }
            try await eventually("在停") { rig.has("child-ending") }
            let saying = Task { for words in ["AFTER-THAT", "AND-THIS"] { try await rig.bridge.send(SessionMessage(text: words), to: id) } }
            for each in ["main", "child"] { try rig.release(each) }
            try await stopping.value
            await #expect(throws: BridgeError.rejected(.stopped), "还没轮到就停了的，说得清没有发出") { try await changing.value }
            try await saying.value
            try await rig.settled(id, replying: "AND-THIS")
            let after = rig.asks.dropFirst(asked).map { String(decoding: $0.body, as: UTF8.self) }
            #expect(after.allSatisfy { $0.contains("AFTER-THAT") } && after.last?.contains(/AFTER-THAT.*AND-THIS/) == true, "只有停完说的两句，一句不少")
            #expect(!after.contains { $0.contains("CHANGED-MY-MIND") || $0.contains("quick done") || $0.contains("was stopped before it finished") })
        }
    }

    /// 它手上还有活时四个子代理交回了结果，他这时说了下一句（或说完了、它在收尾时才交回）：结果和新话（带着图）在同一次请求里交给模型。曾被清掉；
    /// 曾抢在新话前面单独请求模型，那次出错，新话就留到再下一句才办。按的是压缩：压完接着看结果。曾被 dsh 以正忙拒掉；曾留到下一句，闲置回收时就丢了
    @Test(arguments: [true, false], [false, true]) func whatItsAgentsHandedBackIsReadWithYourNextWords(_ early: Bool, _ compacts: Bool) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-handed-back"), child = rig.fake.gate()
            defer { child.openForever() }
            @MainActor func session() -> Session? { rig.bridge.session(id: id) }
            func carries(_ text: String, _ request: FakeRequest) -> Bool { String(decoding: request.body, as: UTF8.self).contains(text) }
            rig.fake.on("HAND-IT-OUT", .calls((1...4).map { .call("subagent", ["description": "Check", "prompt": "THE-CHILD-\($0)"]) }), rig.slow("main"))
            for n in 1...4 { rig.fake.on("THE-CHILD-\(n)", .held(child, then: .say("CHILD-REPORT-\(n)"))) }
            rig.fake.on("CHILD-REPORT", .say("NOTED"))
            rig.fake.on("NEXT-WORDS", .say("GOT-IT"))
            rig.onCompaction(.say("SUMMARY"))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT " + String(repeating: "填充 ", count: 800)), to: id)
            try await eventually("命令在跑，子代理在干") { child.waiting == 4 && rig.has("main-began") }
            let reports = (1...4).map { "CHILD-REPORT-\($0)" }
            if early {
                child.openForever()
                try await eventually("结果交回了，它还没看到") { try rig.recorded(id, reports) }
            }
            let next = SessionMessage(text: "NEXT-WORDS", images: [MessageImage(mimeType: "image/png", data: redPNG)])
            let interrupting = Task { if compacts { try await rig.bridge.command("/compact", in: id) } else { try await rig.bridge.send(next, to: id) } }
            try await eventually("手上的命令在收拾") { rig.has("main-ending") }
            child.openForever()
            try await eventually("结果都交回了") { try rig.recorded(id, reports) }
            try rig.release("main")
            try await interrupting.value
            try await rig.settled(id, replying: compacts ? "NOTED" : "GOT-IT")
            #expect(session()?.errorMessage == nil)
            if compacts {
                try await rig.bridge.send(next, to: id)
                try await rig.settled(id, replying: "GOT-IT")
            }
            let first = try #require(rig.asks.first { carries("CHILD-REPORT", $0) })
            #expect(reports.allSatisfy(first.prompt.contains), "一起看：\(first.prompt)")
            #expect(carries("NEXT-WORDS", first) != compacts && first.images.count == (compacts ? 0 : 1), "\(first.prompt)")
        }
    }

    enum GoalCut: CaseIterable { case spokenAtOnce, spokenWhileItWaits, stoppedWhileItWaits }

    /// 目标自己一轮接一轮往下做。刚定下、还没开始时说了别的，歇在两轮之间等子代理时说了话、按了停止：都到此为止，不再开下一轮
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
            let rounds = Set(rig.asks.flatMap { $0.prompt.matches(of: /Round: (\d+)\//).map { String($0.output.1) } })
            #expect(rounds == (cut == .spokenAtOnce ? [] : ["1"]) && rig.bridge.session(id: id)?.state == .settled)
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

    /// 停止时子代理自己开的后台命令正好做完，另一条停完才做完：都不再叫醒谁（曾在停止报成之后又去请求模型，会话还显示歇着）
    @Test func whatItsAgentsLeftRunningWakesNoOneAfterAStop() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-child-jobs"), woken = rig.fake.gate()
            defer { woken.openForever() }
            func job(_ name: String, until file: String) -> FakeReply {
                .call("bash", ["command": "touch \(name)-began; until [ -e \(file) ]; do sleep 0.02; done; echo \(name)-DONE", "description": name, "run_in_background": true])
            }
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), .say("waiting"))
            rig.fake.on("THE-CHILD", job("first", until: "child-ending"), job("second", until: "second-released"), rig.slow("child"))
            rig.fake.on("background job", .held(woken, then: .say("woken")))
            try await rig.say("HAND-IT-OUT", to: id)
            try await eventually("子代理开了两条后台命令，手上还有一条") { rig.has("first-began") && rig.has("second-began") && rig.has("child-began") }
            let stopping = Task { try await rig.bridge.abort(id) }
            try await eventually("第一条的结果交给了子代理，它还没停完") { try rig.recorded(anywhere: "first-DONE") }
            try rig.release("child")
            try await stopping.value
            try rig.release("second")
            await quietPeriod(.milliseconds(500))
            #expect(woken.waiting == 0 && rig.bridge.session(id: id)?.state == .settled)
        }
    }

    /// Cue 带着的活里，他按的命令没让模型干活（切出计划模式、压缩）：之后子代理交回结果、Cue 那句才被读到，都还是 Cue 的活，
    /// 做完照常是新的一停（曾算成他接手了，Cue 不再往下带）。让模型干活的命令，没等它开口就出错也算他的
    @Test(arguments: ["/plan off", "/compact"], [true, false]) func aCommandThatAsksNothingDoesNotTakeOverTheWork(_ line: String, _ unread: Bool) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-aside"), pid = try #require(rig.bridge.session(id: id)).pid, child = rig.fake.gate(), reading = rig.fake.gate()
            defer { for gate in [child, reading] { gate.openForever() }; _ = kill(pid, SIGCONT) }
            let cue = UUID(), asked = SessionMessage(text: "HAND-IT-OUT " + String(repeating: "填充 ", count: 800), deliveryID: cue.uuidString, policy: .cue)
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), .say("waiting"))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            rig.fake.on("CHILD-REPORT", .held(reading, then: .say("NOTED")))
            rig.onCompaction(.say("SUMMARY"))
            let command = { try await rig.bridge.command(line, opener: TurnOpener(delivery: UUID(), cue: false), in: id) }
            if unread {
                try #require(kill(pid, SIGSTOP) == 0)
                let saying = Task { try await rig.bridge.send(asked, to: id) }, commanding = Task { try await command() }
                await quietPeriod(.milliseconds(150))
                try #require(kill(pid, SIGCONT) == 0)
                try await saying.value
                try await commanding.value
                try await child.reached()
            } else {
                try await rig.bridge.send(asked, to: id)
                try await child.reached()
                try await eventually("说完了，在等子代理") { rig.bridge.session(id: id).map { rig.replies($0).last == "waiting" } == true }
                try await command()
            }
            let before = try #require(rig.bridge.session(id: id)).stateSince
            child.openForever()
            try await reading.reached()
            try await eventually("命令早办完了，在办的是 Cue 的活") { rig.bridge.session(id: id)?.owner?.delivery == cue }
            reading.openForever()
            try await rig.settled(id, replying: "NOTED")
            let session = try #require(rig.bridge.session(id: id))
            #expect(session.turnOpener?.delivery == cue && session.stateSince > before, "\(String(describing: session.turnOpener))")

            let plan = TurnOpener(delivery: UUID(), cue: false)
            rig.fake.on("MY-PLAN", .fail("no quota today", status: 400))
            try await rig.bridge.command("/plan MY-PLAN", opener: plan, in: id)
            try await eventually("出错了") { rig.bridge.session(id: id)?.errorMessage?.contains("no quota today") == true }
            #expect(rig.bridge.session(id: id)?.turnOpener == plan)
        }
    }

    /// 后台命令恰好在它收尾时做完：办完他按的命令接着看结果，不留到他再开口（曾显示歇着，结果没人看）
    @Test func whatFinishesWhileItWindsDownIsReadToo() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-job")
            let job = FakeReply.call("bash", ["command": "until [ -e main-ending ]; do sleep 0.03; done", "description": "job", "run_in_background": true])
            rig.fake.on("START-JOB", job, rig.slow("main"))
            rig.fake.on("background job", .say("JOB-NOTED"))
            try await rig.bridge.send(SessionMessage(text: "START-JOB"), to: id)
            try await eventually("在跑") { rig.has("main-began") }
            let commanding = Task { try await rig.bridge.command("/plan off", in: id) }
            try await eventually("后台命令做完了，它还在收尾") { try rig.recorded(id, ["finished [status: completed"]) }
            try rig.release("main")
            try await commanding.value
            try await rig.settled(id, replying: "JOB-NOTED")
        }
    }
}
#endif
