#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 收下了、dsh 还没读到的话：出错、停下、退出、被杀掉之后，什么时候接着看，什么时候不看。
extension RealDshTests {
    enum Unread: CaseIterable { case failed, stopped, quit, killed }

    /// 收下了、它还没读到，就出错、被停下、退出了 CuePad、被杀掉：这句都在对话里，图与投送 id 都带着，和下一句一起看（曾只留在收件箱里，闲置回收时
    /// 整句没了；曾还没落盘就报送达）。之后照样打得开（曾由插件补写进对话，新会话的第一句这样一补，dsh 就认定记录坏了，再也打不开）
    @Test(arguments: Unread.allCases, [true, false]) func whatItNeverGotToReadIsInTheConversation(_ how: Unread, _ opening: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let gate = rig.work.appending(path: "step-released"), broken = rig.work.appending(path: "step-fails")
            var id = try await rig.open("token-unread")
            let session = try #require(rig.bridge.session(id: id)), file = try #require(session.sessionFile), delivery = UUID()
            @MainActor func shown() throws -> HistoryUpdate { try History.index(file: file, agent: .dsh, from: nil, files: scratchFiles) }
            if !opening {
                try rig.release("step")
                try await rig.say("BEFORE", to: id)
                try await rig.settled(id, replying: "BEFORE")
                try FileManager.default.removeItem(at: gate)
            }
            try await rig.bridge.send(SessionMessage(text: "LOOK-AT-THIS", images: [MessageImage(mimeType: "image/png", data: redPNG)], deliveryID: delivery.uuidString), to: id)
            switch how {
            case .failed:
                try Data().write(to: broken)
                try await eventually("报的是原因") { rig.bridge.session(id: id)?.errorMessage?.contains("no luck today") == true }
                try FileManager.default.removeItem(at: broken)
                try await rig.bridge.end(id)
            case .stopped:
                try await rig.bridge.abort(id)
                try await rig.bridge.end(id)
            case .quit:
                await rig.runtime.stop()()
                try rig.runtime.start()
            case .killed: try #require(kill(session.pid, SIGKILL) == 0)
            }
            try await eventually("在对话里，排在最后；停下的写着停下了") {
                let messages = try shown().messages
                return messages.last { $0.notice == nil }?.deliveryID == delivery && (messages.last?.notice == .stopped) == (how == .stopped)
            }
            #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count { $0.contains("agent/inbox/spliced") } < 20, "曾在退出时空转，几秒里写进几万条")
            id = try await rig.reopen(session)
            if how != .killed { #expect(try shown().recap.lastReply == "" && shown().recap.pendingPrompt == nil, "没有回答，也不在等") }

            try rig.release("step")
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let asked = try #require(rig.asks.last)
            #expect(asked.prompt.contains(/LOOK-AT-THIS[\s\S]*GO-ON/) && asked.images.count == 1, "\(asked.prompt.prefix(300)) \(asked.images.count)")
            try await rig.bridge.end(id)
            id = try await rig.reopen(session)
            try await rig.say("ONCE-MORE", to: id)
            try await rig.settled(id, replying: "ONCE-MORE")
            let said = try shown().messages.filter { $0.role == .known(.user) }
            #expect(said.count { $0.deliveryID == delivery && $0.text.contains("![](cuepad://file/") } == 1 && said.count == (opening ? 3 : 4), "\(said.map(\.text))")
        }
    }

    /// 没读到就出错了的，不自己重来，他按个命令（多半是压缩）它就接着看；是他按停止的、中途退出或被杀掉的不看，等他下一句。歇久了睡过一觉都一样
    @Test(arguments: [(Unread.failed, false), (.failed, true), (.stopped, false), (.stopped, true), (.quit, true), (.killed, true)])
    func aCommandPicksUpWhatItFailedToRead(_ how: Unread, _ slept: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-picks-up")
            let session = try #require(rig.bridge.session(id: id)), broken = rig.work.appending(path: "step-fails")
            try await rig.say("NOT-READ-YET", to: id)
            switch how {
            case .failed:
                try Data().write(to: broken)
                try await eventually("出错了") { try rig.bridge.session(id: id)?.errorMessage != nil && rig.recorded(id, ["no luck today"]) }
                let log = try String(contentsOf: try #require(session.sessionFile), encoding: .utf8)
                #expect(log.components(separatedBy: "no luck today").count == 2, "不自己重来")
                try FileManager.default.removeItem(at: broken)
            case .stopped: try await rig.bridge.abort(id)
            case .quit:
                await rig.runtime.stop()()
                try rig.runtime.start()
            case .killed: try #require(kill(session.pid, SIGKILL) == 0)
            }
            if slept {
                if how == .failed || how == .stopped { try await rig.bridge.end(id) }
                id = try await rig.reopen(session)
            }
            try rig.release("step")
            try await rig.say("/plan off", to: id)
            if how != .failed {
                await quietPeriod(.milliseconds(300))
                #expect(rig.asks.isEmpty && rig.bridge.session(id: id)?.state == .settled)
                try await rig.say("GO-ON", to: id)
            }
            try await rig.settled(id, replying: how == .failed ? "NOT-READ-YET" : "GO-ON")
            #expect(rig.asks.count == 1 && rig.asks.first?.prompt.contains("NOT-READ-YET") == true)
        }
    }

    /// 按停止时它还没看到的（没读到就出错了、别的子代理还在干时按的也是）：子代理交回的不要了，他说的那句、任务改了的提醒留着，和下一句一起看。
    /// 这之前后台命令一条条做完把它叫醒、任务又改了插进一句提醒、他按了别的命令、歇久了睡过一觉，都不顺手把停掉的那句做起来
    @Test(arguments: [false, true]) func whatYouStoppedWaitsForYourNextWords(_ failedFirst: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-waits")
            let session = try #require(rig.bridge.session(id: id)), done = rig.fake.gate(), busy = rig.fake.gate(), noticing = rig.fake.gate()
            let broken = rig.work.appending(path: "step-fails")
            defer { for gate in [done, busy, noticing] { gate.openForever() } }
            func body(_ request: FakeRequest?) -> String { String(decoding: request?.body ?? Data(), as: UTF8.self) }
            rig.fake.on("HAND-IT-OUT", .calls(["DONE", "BUSY"].map { .call("subagent", ["description": "Check", "prompt": "CHILD-\($0)"]) } + ["build", "test"].map {
                .call("bash", ["command": "until [ -e \($0)-released ]; do sleep 0.02; done", "description": $0, "run_in_background": true])
            }), .say("waiting"))
            rig.fake.on("CHILD-DONE", .held(done, then: .say("CHILD-REPORT")))
            rig.fake.on("CHILD-BUSY", .held(busy, then: .say("LATE")))
            try rig.release("step")
            try await rig.say("HAND-IT-OUT", to: id)
            try await eventually("说完了，在等子代理") { done.waiting == 1 && busy.waiting == 1 && rig.replies(session).last == "waiting" }
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            done.openForever()
            try await eventually("子代理交回了") { try rig.recorded(id, ["CHILD-REPORT"]) }
            try await rig.say("NOT-READ-YET", to: id)
            try await rig.bridge.remind("TASK-CHANGED", in: id)
            if failedFirst {
                try Data().write(to: broken)
                try await eventually("没读到就出错了，还在等另一个子代理") { try rig.recorded(id, ["no luck today"]) && rig.bridge.session(id: id)?.state.isWorking == true }
                try FileManager.default.removeItem(at: broken)
            }
            try await rig.bridge.abort(id)
            try rig.release("step")
            var asked = rig.asks.count
            try rig.release("build")
            try await eventually("后台命令做完，它醒来看过了") { rig.asks.count == asked + 1 && rig.bridge.session(id: id)?.state == .settled }
            rig.fake.on("[status: completed", .held(noticing, then: .say("NOTED")))
            try rig.release("test")
            try await noticing.reached()
            try await rig.bridge.remind("CHANGED-AGAIN", in: id)
            noticing.openForever()
            try await eventually("另一条也做完了，提醒也看过了") { rig.asks.count == asked + 3 && rig.bridge.session(id: id)?.state == .settled }
            asked += 3
            for slept in [false, true] {
                if slept {
                    try await rig.bridge.end(id)
                    id = try await rig.reopen(session)
                }
                try await rig.say("/plan off", to: id)
                await quietPeriod(.milliseconds(300))
                #expect(rig.asks.count == asked && rig.bridge.session(id: id)?.state == .settled)
            }
            #expect(!body(rig.asks.last).contains("NOT-READ-YET"))
            try await rig.say(failedFirst ? "/plan GO-ON" : "GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")
            let last = body(rig.asks.last)
            #expect(last.contains(/NOT-READ-YET[\s\S]*TASK-CHANGED[\s\S]*GO-ON/) && !last.contains("CHILD-REPORT"))
        }
    }

    /// 任务改了的提醒刚被它取走、还没读到，他就按了停止：和下一句一起看，它不会照着旧的接着做
    @Test func aReminderItHadNotReadOutlivesAStop() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-reminder"), working = rig.fake.gate()
            defer { working.openForever() }
            rig.fake.on("DO-IT", .held(working, then: .say("DONE")))
            try rig.release("step")
            try await rig.say("DO-IT", to: id)
            try await working.reached()
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            try await rig.bridge.remind("TASK-CHANGED", in: id)
            working.openForever()
            try await eventually("这一步做完，取走了提醒") { try rig.recorded(id, ["\"step/end\""]) }
            try await rig.bridge.abort(id)
            try rig.release("step")
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")
            #expect(rig.asks.count == 2 && rig.asks.last.map { String(decoding: $0.body, as: UTF8.self).contains("TASK-CHANGED") } == true)
        }
    }

    /// 它手上这一步还没做完、或正按他说的压缩着，子代理交回了，任务改了的提醒也来了，都还排着，这时退出 CuePad、进程被杀掉：重开后和下一句一起看，
    /// 中间按过命令、又睡过一觉也一样（曾被 dsh 退出时清空收件箱一起清掉）。是他按停止的，只留提醒，子代理交回的不要了，停完紧接着被杀掉也算数
    @Test(arguments: [(Unread.quit, false), (.killed, false), (.stopped, false), (.quit, true), (.killed, true)])
    func whatWasWaitingWhenItLeftIsReadWithYourNextWords(_ how: Unread, _ compacting: Bool) async throws {
        try await withDshRig { rig in
            var id = try await rig.open("token-left-waiting")
            let session = try #require(rig.bridge.session(id: id)), child = rig.fake.gate(), busy = rig.fake.gate()
            defer { for gate in [child, busy] { gate.openForever() } }
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), compacting ? .say("waiting") : .held(busy, then: .say("LATE")))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            rig.onCompaction(.held(busy, then: .say("LATE")))
            try await rig.say("HAND-IT-OUT " + String(repeating: "payload ", count: compacting ? 2_000 : 1), to: id)
            if compacting {
                try await eventually("说完了，在等子代理") { child.waiting == 1 && rig.replies(session).last == "waiting" }
                try await rig.say("/compact", to: id)
            }
            try await eventually("它还在忙，子代理在干") { busy.waiting == 1 && child.waiting == 1 }
            child.openForever()
            try await eventually("子代理交回了") { try rig.recorded(id, ["CHILD-REPORT"]) }
            if !compacting { try await rig.bridge.remind("TASK-CHANGED", in: id) }
            if how == .stopped {
                try await rig.bridge.abort(id)
                #expect(try rig.recorded(id, ["command/done"]), "停好了就已经落盘")
            }
            if how == .quit {
                await rig.runtime.stop()()
                try rig.runtime.start()
            } else { try #require(kill(session.pid, SIGKILL) == 0) }
            id = try await rig.reopen(session)
            let before = rig.asks.count
            try await rig.say("/plan", to: id)
            await quietPeriod(.milliseconds(300))
            #expect(rig.asks.count == before, "他没再说话，只按了命令")
            try await rig.bridge.end(id)
            id = try await rig.reopen(session)
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let asked = String(decoding: rig.asks.last?.body ?? Data(), as: UTF8.self)
            #expect(asked.contains("CHILD-REPORT") == (how != .stopped) && asked.contains("TASK-CHANGED") == !compacting)
        }
    }

    /// 看过的不重来：后台命令做完，它当场自己看了结果（dsh 0.3 起会收回那条通知）；连着说的两句它一起看了，正答着就退出了 CuePad。重开后他再说话，都不再交一遍
    @Test func whatItHasSeenIsNotReadAgain() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-seen")
            let session = try #require(rig.bridge.session(id: id)), answering = rig.fake.gate()
            defer { answering.openForever() }
            rig.fake.on("START-JOB") { request in
                switch request.step {
                case 0: .call("bash", ["command": "true", "description": "job", "run_in_background": true])
                case 1:
                    .calls([
                        .call("bash", ["command": "until [ -e noticed-released ]; do sleep 0.02; done", "description": "wait"]),
                        .call("job_output", ["job_id": request.results[0].firstMatch(of: /bash-\w+/).map { String($0.output) } ?? ""]),
                    ])
                default: .say("SEEN-IT")
                }
            }
            rig.fake.on("[status: completed", .say("SEEN-IT"))
            try rig.release("step")
            try await rig.say("START-JOB", to: id)
            try await eventually("做完的通知排着") { try rig.recorded(id, ["[status: completed"]) }
            try rig.release("noticed")
            try await rig.settled(id, replying: "SEEN-IT")

            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            rig.fake.on("SECOND", .held(answering, then: .say("LATE")))
            for words in ["FIRST", "/plan SECOND"] { try await rig.say(words, to: id) }
            try rig.release("step")
            try await answering.reached()
            await rig.runtime.stop()()
            try rig.runtime.start()
            id = try await rig.reopen(session)
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let last = try #require(rig.asks.last), said = last.said.joined(separator: "\n")
            #expect(["FIRST", "SECOND"].allSatisfy { said.components(separatedBy: $0).count == 2 } && !last.prompt.contains("[status: completed"), "\(said)")
        }
    }

    /// 旧版 CuePad 里他停掉、没读到的那句，升级后不翻出来
    @Test func whatAnOlderVersionDroppedStaysDropped() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-older")
            let session = try #require(rig.bridge.session(id: id)), file = try #require(session.sessionFile)
            try await rig.say("DROPPED-LONG-AGO", to: id)
            try await rig.bridge.abort(id)
            try await rig.bridge.end(id)
            try await eventually("进程退了，都写完了") { kill(session.pid, 0) != 0 }
            let log = try String(contentsOf: file, encoding: .utf8), older = log.replacing(#","cuepadDelivery":null"#, with: "")
            try #require(older != log)
            try Data(older.utf8).write(to: file)
            id = try await rig.reopen(session)
            try rig.release("step")
            try await rig.say("NEW-WORDS", to: id)
            try await rig.settled(id, replying: "NEW-WORDS")
            #expect(rig.asks.count == 1 && rig.asks.first?.prompt.contains("DROPPED-LONG-AGO") == false)
        }
    }

    /// 他自己装的插件不许它看的（查出密钥之类）：不给它看；插件放回收件箱的，等他下一句一起看。都不一遍遍重交，下一句照答
    @Test(arguments: [false, true]) func whatAPluginTurnsAwayStaysAway(_ returned: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-vetoed"), vetoed = rig.work.appending(path: "step-vetoed"), log = ChangeLog(rig.bridge)
            if returned { try Data().write(to: rig.work.appending(path: "step-returned")) }
            try Data().write(to: vetoed)
            try await rig.say("TURNED-AWAY", to: id)
            try await eventually("歇下了") { log.settles == 1 }
            try FileManager.default.removeItem(at: vetoed)
            try rig.release("step")
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")
            #expect(rig.asks.count == 1 && rig.asks.first?.prompt.contains("TURNED-AWAY") == returned)
        }
    }
}
#endif
