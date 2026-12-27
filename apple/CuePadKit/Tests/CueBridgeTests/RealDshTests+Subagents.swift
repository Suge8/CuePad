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
            rig.fake.on("HAND-IT-OUT", .calls(children), rig.slow("main", 0.6))
            rig.fake.on("QUICK-ONE", .held(quick, then: .say("quick done")))
            rig.fake.on("LONG-ONE", rig.slow("child", 1.2))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT"), to: id)
            try await eventually("都在干") { quick.waiting == 1 && rig.has("main-began") && rig.has("child-began") }

            let asked = rig.fake.requests.count
            try await rig.bridge.send(SessionMessage(text: "CHANGED-MY-MIND"), to: id)
            quick.openForever()
            let stopping = Task {
                try await rig.bridge.abort(id)
                #expect(rig.has("main-ended") && rig.has("child-ended"), "停止报成时都停了")
            }
            try await eventually("在停") { rig.has("child-ending") }
            for words in ["AFTER-THAT", "AND-THIS"] { try await rig.bridge.send(SessionMessage(text: words), to: id) }
            try await stopping.value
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
            rig.fake.on("HAND-IT-OUT", .calls((1...4).map { .call("subagent", ["description": "Check", "prompt": "THE-CHILD-\($0)"]) }), rig.slow("main", 0.8))
            for n in 1...4 { rig.fake.on("THE-CHILD-\(n)", .held(child, then: .say("CHILD-REPORT-\(n)"))) }
            rig.fake.on("CHILD-REPORT", .say("NOTED"))
            rig.fake.on("NEXT-WORDS", .say("GOT-IT"))
            rig.fake.on("CHECKPOINT COMPACTION", .say("SUMMARY"))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT " + String(repeating: "填充 ", count: 800)), to: id)
            try await eventually("命令在跑，子代理在干") { child.waiting == 4 && rig.has("main-began") }
            if early {
                child.openForever()
                let file = try #require(session()?.sessionFile)
                try await eventually("结果交回了，它还没看到") { try String(contentsOf: file, encoding: .utf8).ranges(of: "CHILD-REPORT").count == 4 }
            }
            let next = SessionMessage(text: "NEXT-WORDS", images: [MessageImage(mimeType: "image/png", data: redPNG)])
            if compacts { try await rig.bridge.command("/compact", in: id) } else { try await rig.bridge.send(next, to: id) }
            try await eventually("手上的命令在收拾") { rig.has("main-ending") }
            child.openForever()
            try await rig.settled(id, replying: compacts ? "NOTED" : "GOT-IT")
            #expect(session()?.errorMessage == nil)
            if compacts {
                try await rig.bridge.send(next, to: id)
                try await rig.settled(id, replying: "GOT-IT")
            }
            let first = try #require(rig.fake.requests.first { carries("CHILD-REPORT", $0) })
            #expect((1...4).allSatisfy { first.prompt.contains("CHILD-REPORT-\($0)") }, "一起看：\(first.prompt)")
            #expect(carries("NEXT-WORDS", first) != compacts && first.images.count == (compacts ? 0 : 1), "\(first.prompt)")
        }
    }

    /// 连着交出的两样，它还没开始办第一样：第一样照样办到，图和投送 id 都在。跟着按的是压缩，压完照答（曾留在收件箱里，闲置回收时就丢了）；
    /// 第一样是带着话的命令，两句一起看（曾整条丢掉）
    @Test(arguments: [("LOOK-AT-THIS", "/compact"), ("/plan LOOK-AT-THIS", "AND-THIS")]) func theFirstOfTwoSentTogetherIsNotLost(_ first: String, _ second: String) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-together"), delivery = UUID(), pictured = !first.hasPrefix("/")
            let pid = try #require(rig.bridge.session(id: id)).pid
            try #require(kill(pid, SIGSTOP) == 0)
            defer { _ = kill(pid, SIGCONT) }
            let images = pictured ? [MessageImage(mimeType: "image/png", data: redPNG)] : []
            try await rig.bridge.send(SessionMessage(text: first, images: images, deliveryID: delivery.uuidString), to: id)
            let next = Task { try await rig.say(second, to: id) }
            await quietPeriod(.milliseconds(150))
            try #require(kill(pid, SIGCONT) == 0)
            try await next.value
            try await rig.settled(id, replying: "LOOK-AT-THIS")
            let session = try #require(rig.bridge.session(id: id)), asked = try #require(rig.fake.requests.first { $0.prompt.contains("LOOK-AT-THIS") })
            #expect(asked.images.count == images.count && asked.prompt.contains("AND-THIS") != pictured && session.errorMessage == nil, "\(asked.prompt)")
            #expect(try rig.messages(session).filter { $0.role == .known(.user) }.map(\.deliveryID).first == delivery)
        }
    }
}
#endif
