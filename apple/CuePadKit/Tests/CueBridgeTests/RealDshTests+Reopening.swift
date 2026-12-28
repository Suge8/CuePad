#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 退出了 CuePad、进程没了、升级了，再打开 dsh 的会话：没看过的都在，看过的不重来。
extension RealDshTests {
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
            if !compacting { try await rig.remind("TASK-CHANGED", in: id) }
            if how == .stopped {
                try await rig.bridge.abort(id)
                #expect(try rig.recorded(id, ["command/done"]), "停好了就已经落盘")
            }
            let before = rig.asks.count
            if how == .quit {
                await rig.runtime.stop()()
                try rig.runtime.start()
            } else { try #require(kill(session.pid, SIGKILL) == 0) }
            id = try await rig.reopen(session)
            try await rig.say("/plan", to: id)
            await quietPeriod(.milliseconds(300))
            #expect(rig.asks.count == before, "退出时、他只按了命令时，都没让它接着做")
            try await rig.bridge.end(id)
            id = try await rig.reopen(session)
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let asked = String(decoding: rig.asks.last?.body ?? Data(), as: UTF8.self)
            #expect(asked.contains("CHILD-REPORT") == (how != .stopped) && asked.contains("TASK-CHANGED") == !compacting)
        }
    }

    /// 按了停止，派出的子代理或它手上的命令还在收拾，后台命令这时做完了，没等停好 CuePad 就退出了、进程没了：重开后照停止的规矩结清，
    /// 那条通知不跟着下一句冒出来
    @Test(arguments: [(Unread.quit, true), (.killed, false)]) func aStopCutShortIsSettledWhenItComesBack(_ how: Unread, _ child: Bool) async throws {
        try await withDshRig { rig in
            var id = try await rig.open("token-cut-stop")
            let session = try #require(rig.bridge.session(id: id))
            defer { try? rig.release("slow") }
            let job = FakeReply.call("bash", ["command": "until [ -e job-released ]; do sleep 0.02; done", "description": "job", "run_in_background": true])
            if child {
                rig.fake.on("DO-IT", .calls([job, .call("subagent", ["description": "Check", "prompt": "THE-CHILD"])]), .say("waiting"))
                rig.fake.on("THE-CHILD", rig.slow("slow"))
            } else { rig.fake.on("DO-IT", job, rig.slow("slow")) }
            try await rig.say("DO-IT", to: id)
            try await eventually("手上的命令在跑") { rig.has("slow-began") && (!child || rig.replies(session).last == "waiting") }
            let stopping = Task { try await rig.bridge.abort(id) }
            try await eventually("在收拾") { rig.has("slow-ending") }
            try rig.release("job")
            try await eventually("后台命令做完了") { try rig.recorded(id, ["[status: completed"]) }
            if how == .killed { try #require(kill(session.pid, SIGKILL) == 0) } else {
                let quitting = Task { await rig.runtime.stop()() }
                await quietPeriod(.milliseconds(100))
                try rig.release("slow")
                await quitting.value
                try rig.runtime.start()
            }
            _ = await stopping.result
            id = try await rig.reopen(session)
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")
            #expect(rig.asks.last?.prompt.contains("[status: completed") == false)
        }
    }

    /// 看过的不重来：连着说的两句它一起看了，正答着；或后台命令做完它自己看了结果，同一批里还有一条命令在跑，他按了别的命令。退出 CuePad、进程没了，
    /// 重开后他再说话，都不再交一遍；只按了命令，也不为看过的再问一次模型（dsh 0.3 起会收回那条做完的通知，曾又放回去）
    @Test(arguments: [false, true], [Unread.quit, .killed]) func whatItHasSeenIsNotReadAgain(_ looked: Bool, _ how: Unread) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-seen")
            let session = try #require(rig.bridge.session(id: id)), answering = rig.fake.gate()
            defer { answering.openForever() }
            rig.fake.on("SECOND", .held(answering, then: .say("LATE")))
            rig.fake.on("[status: completed", .say("NOTED"))
            rig.fake.on("START-JOB") { request in
                func waiting(for file: String, _ name: String) -> FakeReply { .call("bash", ["command": "touch \(name); until [ -e \(file) ]; do sleep 0.02; done", "description": name]) }
                guard request.step > 0 else { return .call("bash", ["command": "echo JOB-'RESULT'", "description": "job", "run_in_background": true]) }
                let job = request.results[0].firstMatch(of: /bash-\w+/).map { String($0.output) } ?? ""
                return .calls([waiting(for: "noticed", "first"), .call("job_output", ["job_id": job]), waiting(for: "never", "last")])
            }
            for words in looked ? ["START-JOB"] : ["FIRST", "/plan SECOND"] { try await rig.say(words, to: id) }
            try rig.release("step")
            if looked {
                try await eventually("做完的通知排着") { try rig.recorded(id, ["[status: completed"]) }
                try Data().write(to: rig.work.appending(path: "noticed"))
                try await eventually("看到结果了，还有一条在跑") { try rig.has("last") && rig.recorded(id, ["JOB-RESULT"]) }
                let asked = rig.asks.count, withdrawn = try rig.recorded(id, [#""outcome":"canceled""#])
                try await rig.say("/plan off", to: id)
                try await eventually("办完歇下") { rig.bridge.session(id: id)?.state == .settled }
                #expect(rig.asks.count == asked || !withdrawn)
            } else { try await answering.reached() }
            func notices() throws -> Int {
                try String(contentsOf: try #require(session.sessionFile), encoding: .utf8).split(separator: "\n").count { $0.contains("user/message") && $0.contains("[status: completed") }
            }
            let noticed = try notices()
            if how == .killed { try #require(kill(session.pid, SIGKILL) == 0) } else {
                await rig.runtime.stop()()
                try rig.runtime.start()
            }
            id = try await rig.reopen(session)
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let last = try #require(rig.asks.last), said = last.said.joined(separator: "\n")
            #expect(["FIRST", "SECOND", "START-JOB"].map { said.components(separatedBy: $0).count - 1 } == (looked ? [0, 0, 1] : [1, 1, 0]), "\(said)")
            #expect(try notices() == noticed)
        }
    }

    /// 旧版 CuePad 里他停掉、没读到的那句，升级后不翻出来；升级后头一件事就是定个目标，它派出的子代理交回的照样留着，退出也不丢
    @Test func whatAnOlderVersionDroppedStaysDropped() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-older")
            let session = try #require(rig.bridge.session(id: id)), file = try #require(session.sessionFile), child = rig.fake.gate(), busy = rig.fake.gate()
            defer { for gate in [child, busy] { gate.openForever() } }
            try await rig.say("DROPPED-LONG-AGO", to: id)
            try await rig.bridge.abort(id)
            try await rig.bridge.end(id)
            try await eventually("进程退了，都写完了") { kill(session.pid, 0) != 0 }
            let log = try String(contentsOf: file, encoding: .utf8), older = log.replacing(#","cuepadDelivery":null"#, with: "")
            try #require(older != log)
            try Data(older.utf8).write(to: file)
            id = try await rig.reopen(session)
            try rig.release("step")
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), .held(busy, then: .say("LATE")))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            try await rig.say("/goal HAND-IT-OUT", to: id)
            try await eventually("它还在想，子代理在干") { busy.waiting == 1 && child.waiting == 1 }
            child.openForever()
            try await eventually("子代理交回了") { try rig.recorded(id, ["CHILD-REPORT"]) }
            await rig.runtime.stop()()
            try rig.runtime.start()
            id = try await rig.reopen(session)
            rig.fake.on("NEW-WORDS", .say("ANSWERED"))
            try await rig.say("NEW-WORDS", to: id)
            try await rig.settled(id, replying: "ANSWERED")
            #expect(rig.asks.last?.prompt.contains("CHILD-REPORT") == true && !rig.asks.contains { $0.said.joined().contains("DROPPED-LONG-AGO") })
        }
    }
}
#endif
