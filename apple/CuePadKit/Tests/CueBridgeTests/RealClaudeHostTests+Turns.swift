#if os(macOS)
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Testing
@testable import CueBridge

extension RealClaudeHostTests {
    @Test func stoppingAnAnswerInProgressLetsTheNextMessageThrough() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let gate = testbed.model.gate()
            testbed.on("茶叶史", .held(gate, then: .say("LATE")))
            testbed.on("只回复 AFTER", .say("AFTER"))

            let writing = Task { try await testbed.bridge.send(SessionMessage(text: "写一篇两千字的茶叶史"), to: id) }
            try await gate.reached()
            try await eventually("在跑") { testbed.bridge.session(id: id)?.state.isWorking == true }
            try await testbed.bridge.abort(id)
            try await eventually("停下") { testbed.bridge.session(id: id)?.state == .settled }
            _ = try await writing.value
            try await eventually("假模型被断开") { gate.waiting == 0 }

            let after = Date()
            try await testbed.bridge.send(SessionMessage(text: "只回复 AFTER"), to: id)
            try await testbed.waitForTurn(id, since: after)
            try await testbed.waitForDraftLanded(id)
            let said = try testbed.transcript(testbed.bridge.session(id: id)?.sessionFile).messages
            #expect(said.last?.text == "AFTER" && !said.contains { $0.text.contains("LATE") }, "\(said.map(\.text))")
        }
    }

    @Test func aReplyHeldMidStreamFinishesOnceReleased() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let gate = testbed.model.gate()
            testbed.on("说一半", .stream(["前半句，", "后半句"], until: gate))

            let after = Date()
            let sending = Task { try await testbed.bridge.send(SessionMessage(text: "说一半"), to: id) }
            try await gate.reached()
            try await eventually("在跑") { testbed.bridge.session(id: id)?.state.isWorking == true }
            #expect((try? testbed.transcript(testbed.bridge.session(id: id)?.sessionFile))?.recap.lastReply == nil)

            gate.open()
            _ = try await sending.value
            try await testbed.waitForTurn(id, since: after)
            try await testbed.waitForDraftLanded(id)
            #expect(try testbed.transcript(testbed.bridge.session(id: id)?.sessionFile).recap.lastReply == "前半句，后半句")
            #expect(testbed.bridge.session(id: id)?.state == .settled)
        }
    }

    /// 模型地址是不转 auto 安全检查的网关（这里的假模型就是）：头一回被拒就换成逐条问，被拒的那一步重做时经 CuePad 问，批准了命令跑成。
    /// 补给模型的那句话不显示在对话里，被拒到重做之间会话不歇下（不报做完）。
    @Test func aGatewayWithoutAutoModesCheckAsksEachStepInstead() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let touched = testbed.work.appending(path: "gateway.txt")
            // 在工作目录里 touch 算改文件，auto 不经安全检查就放行；python3 写文件要检查
            let command = #"python3 -c "open('\#(touched.path)', 'w')""#
            let touch = FakeReply.call("Bash", ["command": command, "description": "touch"])
            testbed.on("GATEWAY") { $0.step == 0 ? touch : .say(FileManager.default.fileExists(atPath: touched.path) ? "DONE" : "REFUSED") }

            let log = ChangeLog(testbed.bridge)
            try await testbed.bridge.send(SessionMessage(text: "GATEWAY touch it"), to: id)
            try await eventually("被拒后换成逐条问，重做那一步时问你") { testbed.bridge.session(id: id)?.question != nil }
            let permission = try #require(testbed.bridge.session(id: id)?.question)
            #expect(permission.text.contains(touched.path), "\(permission.text)")
            #expect(!FileManager.default.fileExists(atPath: touched.path), "没答之前不跑")
            try await testbed.bridge.answer(.confirmed(true), to: try #require(permission.promptID), in: id)

            // 等事件流里收到歇下（下面数的是它），不等桥上的快照：快照先变，记事件的那一路在负载高时晚到
            try await eventually("命令跑成、这一轮做完") { FileManager.default.fileExists(atPath: touched.path) && log.states.last == .settled }
            try await testbed.waitForDraftLanded(id)
            let said = try testbed.transcript(testbed.bridge.session(id: id)?.sessionFile).messages
            #expect(said.last?.text == "DONE", "\(said.map(\.text))")
            #expect(!said.contains { $0.text.contains("Retry the step") }, "补的那句不显示：\(said.map(\.text))")
            #expect(log.settles == 1, "被拒的那一轮收尾时不歇下：\(log.states)")
        }
    }

    /// 走查（12-25）：一次问两题，CuePad 里答不了。逐题问，能选几项的选好几项一起交，都答完一起交回。
    @Test func severalQuestionsAtOnceAreAnsweredOneByOne() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            @Sendable func ask(_ header: String, _ question: String, _ options: [String], multi: Bool) -> [String: any Sendable] {
                ["header": header, "question": question, "multiSelect": multi, "options": options.map { ["label": $0, "description": "\($0) it is"] }]
            }
            testbed.on("QUESTIONS") { request in
                request.step == 0
                    ? .call("AskUserQuestion", ["questions": [ask("Lang", "Which language?", ["Chinese", "English"], multi: false), ask("Extras", "Which extras?", ["Images", "Tables"], multi: true)]])
                    : .say("GOT \(request.results.last ?? "")")
            }
            try await testbed.bridge.send(SessionMessage(text: "QUESTIONS please"), to: id)
            try await eventually("问第一题") { testbed.bridge.session(id: id)?.question != nil }
            let first = try #require(testbed.bridge.session(id: id)?.question)
            #expect(first.text.contains("Which language?") && first.kind == .known(.select) && first.options == ["Chinese", "English"])
            #expect(first.notes == ["Chinese": "Chinese it is", "English": "English it is"] && first.place == .init(1, of: 2))
            try await testbed.bridge.answer(.option("Chinese"), to: try #require(first.promptID), in: id)
            try await eventually("接着问第二题") { testbed.bridge.session(id: id)?.question?.text.contains("Which extras?") == true }
            let second = try #require(testbed.bridge.session(id: id)?.question)
            #expect(second.kind == .known(.select) && second.multiple == true && second.options == ["Images", "Tables"] && second.place == .init(2, of: 2))
            try await testbed.bridge.answer(.options(["Images", "Tables"]), to: try #require(second.promptID), in: id)
            try await eventually("两个答案都拿到，歇下") { testbed.bridge.session(id: id)?.state == .settled }
            try await testbed.waitForDraftLanded(id)
            let reply = try testbed.transcript(testbed.bridge.session(id: id)?.sessionFile).recap.lastReply ?? ""
            #expect(reply.contains("Chinese") && reply.contains("Images, Tables"), "\(reply)")
        }
    }

    /// 审查（12-25）：同一条回答里并行问两次，后一次顶掉前一次，答完后会话一直卡着。
    @Test func twoAskCallsAtOnceAreAnsweredInTurn() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            @Sendable func ask(_ question: String) -> FakeReply {
                .call("AskUserQuestion", ["questions": [["header": "H", "question": question, "options": [["label": "A", "description": "a"], ["label": "B", "description": "b"]]] as [String: any Sendable]]])
            }
            testbed.on("BOTH") { $0.step == 0 ? .calls([ask("First?"), ask("Second?")]) : .say("GOT") }
            try await testbed.bridge.send(SessionMessage(text: "BOTH please"), to: id)
            try await eventually("两问都到了") { testbed.bridge.session(id: id)?.question?.behind == 1 }
            for left in [1, nil] {
                let question = try #require(testbed.bridge.session(id: id)?.question)
                #expect(question.behind == left)
                try await testbed.bridge.answer(.option("A"), to: try #require(question.promptID), in: id)
            }
            try await eventually("两次都答了，接着做完") { testbed.bridge.session(id: id)?.state == .settled }
        }
    }

    /// 题面只有问题本身：小标签不要，选项的说明跟着选项走。
    @Test func aChoiceIsAskedWithItsNotesOnTheOptions() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let question: [String: any Sendable] = [
                "header": "数据库", "question": "用 Postgres 还是 SQLite？", "multiSelect": false,
                "options": [["label": "Postgres", "description": "要起服务"], ["label": "SQLite", "description": "一个文件"]],
            ]
            testbed.on("选数据库") { $0.step == 0 ? .call("AskUserQuestion", ["questions": [question]]) : .say($0.results.last ?? "NO RESULT") }

            try await testbed.bridge.send(SessionMessage(text: "选数据库"), to: id)
            try await eventually("等你选") { testbed.bridge.session(id: id)?.question != nil }
            let asked = try #require(testbed.bridge.session(id: id)?.question)
            #expect(asked.text == "用 Postgres 还是 SQLite？" && asked.notes == ["Postgres": "要起服务", "SQLite": "一个文件"], "\(asked)")
            try await testbed.bridge.answer(.option("SQLite"), to: try #require(asked.promptID), in: id)
            try await eventually("按你选的接着做完") {
                (try? testbed.transcript(testbed.bridge.session(id: id)?.sessionFile))?.recap.lastReply?.contains("SQLite") == true
            }
        }
    }

    @Test func stoppingARunningToolEndsItsCommand() async throws {
        try await ClaudeTestbed.run(settings: #"{"permissions": {"allow": ["Bash"]}}"#) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let never = testbed.work.appending(path: "never.txt"), pidFile = testbed.work.appending(path: "tool.pid")
            testbed.on("SLEEP") { $0.step == 0 ? .call("Bash", ["command": slowTool(pidFile, never), "description": "slow"]) : .say("SLEPT") }
            testbed.on("只回复 AFTER", .say("AFTER"))

            try await testbed.bridge.send(SessionMessage(text: "SLEEP now"), to: id)
            try await eventually("在跑命令") { testbed.bridge.session(id: id)?.state == .tool && toolPid(pidFile) != nil }
            try await testbed.bridge.abort(id)
            try await eventually("停下") { testbed.bridge.session(id: id)?.state == .settled }
            try await eventually("命令的进程退了") { kill(toolPid(pidFile)!, 0) != 0 }

            let after = Date()
            try await testbed.bridge.send(SessionMessage(text: "只回复 AFTER"), to: id)
            try await testbed.waitForTurn(id, since: after)
            try await testbed.waitForDraftLanded(id)
            #expect(try testbed.transcript(testbed.bridge.session(id: id)?.sessionFile).recap.lastReply == "AFTER")
            #expect(!FileManager.default.fileExists(atPath: never.path))
        }
    }

    @Test(arguments: [false, true]) func aMessageWhileBusyStopsTheTurnAndStartsANewOne(toolRunning: Bool) async throws {
        try await ClaudeTestbed.run(settings: toolRunning ? #"{"permissions": {"allow": ["Bash"]}}"# : #"{"permissions": {"ask": ["Bash(touch *)"]}}"#) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let never = testbed.work.appending(path: "never.txt"), pidFile = testbed.work.appending(path: "tool.pid")
            let command = toolRunning ? slowTool(pidFile, never) : "touch \(never.path)"
            testbed.on("ZEBRA") { $0.step == 0 ? .call("Bash", ["command": command, "description": "zebra"]) : .say("ZEBRA") }
            testbed.on("只回复 MANGO", .say("MANGO"))

            try await testbed.bridge.send(SessionMessage(text: "ZEBRA go"), to: id)
            if toolRunning {
                try await eventually("在跑命令") { testbed.bridge.session(id: id)?.detail?.contains("time.sleep(100") == true && toolPid(pidFile) != nil }
            } else {
                _ = try await testbed.waitForQuestion(id)
            }
            let delivery = UUID().uuidString
            let asked = Date()
            try await testbed.bridge.send(SessionMessage(text: "只回复 MANGO", deliveryID: delivery), to: id)
            try await testbed.waitForTurn(id, since: asked)
            try await testbed.waitForDraftLanded(id)

            if toolRunning { try await eventually("命令的进程退了") { kill(toolPid(pidFile)!, 0) != 0 } }
            let session = try #require(testbed.bridge.session(id: id))
            #expect(session.state == .settled && session.question == nil)
            #expect(!FileManager.default.fileExists(atPath: never.path))
            let said = try testbed.transcript(session.sessionFile).messages
            let mango = try #require(said.firstIndex { $0.deliveryID == UUID(uuidString: delivery) })
            #expect(said[..<mango].contains { $0.text == ChatNotice.stopped.rawValue }, "\(said.map(\.text))")
            #expect(said.last?.text.contains("MANGO") == true, "\(said.map(\.text))")
        }
    }
}

private func slowTool(_ pidFile: URL, _ never: URL) -> String {
    #"python3 -c "import os, time; time.sleep(100 + 0 * open('\#(pidFile.path)', 'w').write(str(os.getpid())))" && touch \#(never.path)"#
}

private func toolPid(_ pidFile: URL) -> pid_t? { (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0) } }
#endif
