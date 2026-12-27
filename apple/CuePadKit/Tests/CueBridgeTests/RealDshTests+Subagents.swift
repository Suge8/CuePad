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

    /// 它手上的命令要收拾一会儿才停：他说了一句又改成停止，一个子代理恰好这时做完，都不让它接着干（曾又去请求模型，停止一直等着）；停完马上说的一句照常答
    @Test func whileItIsWindingDownNothingWakesItAgain() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-winding-down"), quick = rig.fake.gate()
            defer { quick.openForever() }
            let children: [FakeReply] = ["QUICK-ONE", "LONG-ONE"].map { .call("subagent", ["description": "Check", "prompt": $0]) }
            rig.fake.on("HAND-IT-OUT", .calls(children), rig.slow("main", 0.6))
            rig.fake.on("QUICK-ONE", .held(quick, then: .say("quick done")))
            rig.fake.on("LONG-ONE", rig.slow("child", 1.2))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT"), to: id)
            try await eventually("都在干") { quick.waiting == 1 && rig.has("main-began") && rig.has("child-began") }

            let asked = rig.fake.requests.count, speaking = Task { try await rig.bridge.send(SessionMessage(text: "CHANGED-MY-MIND"), to: id) }
            await quietPeriod(.milliseconds(60))
            quick.openForever()
            try await rig.bridge.abort(id)
            _ = await speaking.result
            #expect(rig.has("child-ended") && rig.fake.requests.count == asked && rig.bridge.session(id: id)?.state == .settled)
            try await rig.bridge.send(SessionMessage(text: "AFTER-THAT"), to: id)
            try await rig.settled(id, replying: "AFTER-THAT")
        }
    }

    /// 他刚说了下一句又按停止：上一轮已经收尾，那句没交出去，子代理还在干。也一起停；停着时连说的两句，等停完一句不少地交给它
    @Test func aStopRightAfterYouSpeakStopsItsAgentsToo() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-stop-after-speaking")
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), rig.slow("main", 0.4))
            rig.fake.on("THE-CHILD", rig.slow("child", 0.6))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT"), to: id)
            try await eventually("都在干") { rig.has("main-began") && rig.has("child-began") }
            let speaking = Task { try await rig.bridge.send(SessionMessage(text: "NEVER-SENT"), to: id) }
            try await eventually("上一轮在收尾") { rig.has("main-ending") }
            speaking.cancel()
            try await eventually("上一轮收尾了") { rig.bridge.session(id: id)?.state == .settled }
            #expect(!rig.has("child-ending"), "说下一句不停子代理")

            try await rig.bridge.abort(id)
            rig.fake.on("AND-THIS", .say("GOT-BOTH"))
            for words in ["AFTER-THAT", "AND-THIS"] { try await rig.bridge.send(SessionMessage(text: words), to: id) }
            try await rig.settled(id, replying: "GOT-BOTH")
            #expect(rig.has("child-ended") && rig.fake.requests.contains { $0.prompt.contains(/AFTER-THAT[^A-Z]+AND-THIS/) })
            #expect(!rig.fake.requests.contains { $0.prompt.contains("NEVER-SENT") || $0.prompt.contains("was stopped before it finished") })
        }
    }

    enum HandedBack: CaseIterable { case beforeYouSpeak, whileItWindsDown, beforeYouCompact }

    /// 它手上还有活时子代理交回了结果，他这时说了下一句（或按了压缩）。结果曾被清掉；曾抢在新话前面单独请求模型，那次出错，新话就留到再下一句才办；
    /// 压缩曾被 dsh 以正忙拒掉
    @Test(arguments: HandedBack.allCases) func whatItsAgentsHandedBackGoesWithYourNextWords(_ when: HandedBack) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-handed-back"), child = rig.fake.gate(), report = rig.fake.gate()
            defer { child.openForever(); report.openForever() }
            @MainActor func session() -> Session? { rig.bridge.session(id: id) }
            func carries(_ text: String, _ request: FakeRequest) -> Bool { !request.isTitle && String(decoding: request.body, as: UTF8.self).contains(text) }
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), rig.slow("main", 0.8))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            rig.fake.on("CHILD-REPORT", .held(report, then: .fail("the report alone fails")))
            rig.fake.on("NEXT-WORDS", .say("GOT-BOTH"))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT"), to: id)
            try await eventually("命令在跑，子代理在干") { child.waiting == 1 && rig.has("main-began") }
            if when == .beforeYouSpeak {
                child.openForever()
                let file = try #require(session()?.sessionFile)
                try await eventually("结果交回了，它还没看到") { try String(contentsOf: file, encoding: .utf8).contains("CHILD-REPORT") }
            }
            let speaking = Task { try await rig.say(when == .beforeYouCompact ? "/compact" : "NEXT-WORDS", to: id) }
            try await eventually("手上的命令在收拾") { rig.has("main-ending") }
            child.openForever()
            try await speaking.value
            if when == .beforeYouCompact {
                try await eventually("压完歇下") { session()?.state.isWorking == false }
                #expect(session()?.errorMessage?.contains("active compaction") != true, "\(session()?.errorMessage ?? "")")
                try await rig.bridge.send(SessionMessage(text: "NEXT-WORDS"), to: id)
            }
            try await rig.settled(id, replying: "GOT-BOTH")
            #expect(rig.fake.requests.first { carries("NEXT-WORDS", $0) }.map { carries("CHILD-REPORT", $0) } == true, "头一次把新话交给模型时，结果也在里面")
        }
    }
}
#endif
