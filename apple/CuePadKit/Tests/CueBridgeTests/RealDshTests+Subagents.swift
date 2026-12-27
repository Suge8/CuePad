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

            let asked = rig.fake.requests.count
            try await rig.bridge.abort(id)
            #expect(children.waiting == 0 && rig.fake.requests.count == asked && session()?.state == .settled, "停下报成时子代理都停了，没有谁再问过模型")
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

            let asked = rig.fake.requests.count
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
            await #expect(throws: CancellationError.self, "还没轮到就停了的，不说成交出了") { try await changing.value }
            try await saying.value
            try await rig.settled(id, replying: "AND-THIS")
            let after = rig.fake.requests.dropFirst(asked).filter { !$0.isTitle }.map { String(decoding: $0.body, as: UTF8.self) }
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
            func carries(_ text: String, _ request: FakeRequest) -> Bool { !request.isTitle && String(decoding: request.body, as: UTF8.self).contains(text) }
            rig.fake.on("HAND-IT-OUT", .calls((1...4).map { .call("subagent", ["description": "Check", "prompt": "THE-CHILD-\($0)"]) }), rig.slow("main"))
            for n in 1...4 { rig.fake.on("THE-CHILD-\(n)", .held(child, then: .say("CHILD-REPORT-\(n)"))) }
            rig.fake.on("CHILD-REPORT", .say("NOTED"))
            rig.fake.on("NEXT-WORDS", .say("GOT-IT"))
            rig.fake.on("CHECKPOINT COMPACTION", .say("SUMMARY"))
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
            let first = try #require(rig.fake.requests.first { carries("CHILD-REPORT", $0) })
            #expect(reports.allSatisfy(first.prompt.contains), "一起看：\(first.prompt)")
            #expect(carries("NEXT-WORDS", first) != compacts && first.images.count == (compacts ? 0 : 1), "\(first.prompt)")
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
