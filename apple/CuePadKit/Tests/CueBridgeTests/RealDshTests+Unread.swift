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

    /// 先来的先看：他按的带话的命令它还没读，任务改了的提醒来了，他又说了一句，中间进程没了也一样（曾把提醒排到原来那句前面）。来的是后台命令
    /// 做完的通知，随后又按了停止：两句和下一句一起看，图与投送 id 都在（曾把命令替他说的那句换回没记投送 id 的旧样子，之后说的连图一起不声不响没了）
    @Test(arguments: [(false, false), (true, false), (true, true)]) func whatCameFirstIsReadFirst(_ killed: Bool, _ stopped: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-order")
            let session = try #require(rig.bridge.session(id: id)), first = UUID(), second = UUID()
            rig.fake.on("START-JOB", .call("bash", ["command": "until [ -e job-released ]; do sleep 0.02; done", "description": "job", "run_in_background": true]), .say("waiting"))
            try rig.release("step")
            try await rig.say("START-JOB", to: id)
            try await rig.settled(id, replying: "waiting")
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            try await rig.bridge.send(SessionMessage(text: "/plan DO-IT", deliveryID: first.uuidString), to: id)
            if stopped {
                try rig.release("job")
                try await eventually("后台命令做完了") { try rig.recorded(id, ["[status: completed"]) }
            } else { try await rig.bridge.remind("TASK-CHANGED", in: id) }
            if killed {
                try #require(kill(session.pid, SIGKILL) == 0)
                id = try await rig.reopen(session)
            }
            try await rig.bridge.send(SessionMessage(text: "AND-THIS", images: [MessageImage(mimeType: "image/png", data: redPNG)], deliveryID: second.uuidString), to: id)
            if stopped { try await rig.bridge.abort(id) }
            try rig.release("step")
            if stopped { try await rig.say("GO-ON", to: id) }
            try await rig.settled(id, replying: stopped ? "GO-ON" : "AND-THIS")
            let asked = try #require(rig.asks.last), inOrder = stopped ? /DO-IT[\s\S]*AND-THIS[\s\S]*GO-ON/ : /DO-IT[\s\S]*TASK-CHANGED[\s\S]*AND-THIS/
            #expect(asked.said.joined().contains(inOrder) && asked.images.count == 1, "\(asked.said) \(asked.images.count)")
            #expect(try rig.messages(session).compactMap(\.deliveryID) == [first, second])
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
