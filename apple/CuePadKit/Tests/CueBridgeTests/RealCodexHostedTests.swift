#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

@MainActor
@Suite(RealAgents.needs(.codex), RealAgents.tiered)
struct RealCodexHostedTests {
    func open(_ rig: CodexRig, _ token: String) async throws -> Session.ID {
        let id = try await rig.runtime.open(in: rig.codex.work, launchToken: token, name: nil, model: nil, thinking: nil)
        let opened = try #require(rig.bridge.session(id: id))
        #expect(opened.agent == .codex && opened.launchToken == token)
        return id
    }

    // MARK: 发送

    @Test func aMessageWithAnImageReachesTheModelAndTheAnswerLandsInTheTranscript() async throws {
        try await withCodexRig { rig in
            rig.model.on("What color is this image") { .say($0.images.isEmpty ? "I see no image" : "red") }
            let log = ChangeLog(rig.bridge)
            let id = try await open(rig, "token-1")
            let delivery = UUID()
            let image = MessageImage(mimeType: "image/png", data: try solidPNG(red: 1, green: 0, blue: 0))
            try await rig.bridge.send(SessionMessage(text: "What color is this image? Answer with one lowercase word.", images: [image], deliveryID: delivery.uuidString), to: id)
            // 上下文余量（`thread/tokenUsage/updated`）、歇下（Stop 钩子）与会话文件里的回答走三条通道，先后不定：一起等
            try await eventually("这一轮做完、报了上下文余量、回答落盘") {
                log.states.contains(.thinking) && rig.bridge.session(id: id).map {
                    $0.state == .settled && $0.context?.window ?? 0 > 0 && rig.replies($0).last == "red"
                } == true
            }

            let request = try #require(rig.model.requests.last { $0.prompt.contains("What color is this image?") })
            #expect(request.api == .responses && request.model == codexTestModel && request.images.count == 1, "\(request.path) \(request.model) \(request.images)")
            #expect(rig.draftLanded(id))
            let session = try #require(rig.bridge.session(id: id))
            let mine = try #require(try rig.transcript(session).messages.first { $0.role == .known(.user) })
            #expect(mine.deliveryID == delivery)
            #expect(mine.text.hasPrefix("What color is this image?") && mine.text.contains("![](cuepad://file/"))
        }
    }

    @Test func theFinalAnswerIsStillSpeakingAfterACommentaryOfTheSameTurnHasBeenWritten() async throws {
        try await withCodexRig { rig in
            let hold = rig.model.gate()
            rig.model.on("Say hi") { _ in .say("hi") }
            rig.model.on("Explain slowly") { _ in .commentary("Looking it up.", then: .stream(["Final ", "answer"], until: hold)) }
            let id = try await open(rig, "token-1")
            try await rig.bridge.send(SessionMessage(text: "Say hi", images: []), to: id)
            try await eventually("上一轮的回答落盘、歇下") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "hi" } == true
            }

            try await rig.bridge.send(SessionMessage(text: "Explain slowly", images: []), to: id)
            try await hold.reached()
            let file = try #require(rig.bridge.session(id: id)?.sessionFile)
            try await eventually("说明已写进会话文件，最终回答在出字") {
                (try? String(contentsOf: file, encoding: .utf8))?.contains("Looking it up.") == true
                    && rig.bridge.slots.first { $0.id == id }?.draft?.text == "Final answer"
            }
            #expect(!rig.draftLanded(id))

            hold.open()
            try await eventually("最终回答落盘、歇下") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "Final answer" } == true
            }
            #expect(rig.draftLanded(id))
            let replies = try #require(rig.bridge.session(id: id).map(rig.replies))
            #expect(replies == ["hi", "Final answer"], "说明不进对话：\(replies)")
        }
    }

    @Test func aHostedSessionIsConfiguredInPlace() async throws {
        try await withCodexRig { rig in
            let id = try await open(rig, "token-config")
            try await eventually("模型清单报上来") { rig.bridge.session(id: id)?.availableModels.isEmpty == false }
            let session = try #require(rig.bridge.session(id: id))
            let other = try #require(session.availableModels.first { $0.key.id != codexTestModel })
            try await rig.bridge.configure(SessionConfig(model: other.key), in: id)
            #expect(rig.bridge.session(id: id)?.model?.key == other.key)
            try await rig.bridge.configure(SessionConfig(model: ModelKey(provider: CodexModel.provider, id: codexTestModel), thinking: .high, name: "看图"), in: id)
            #expect(rig.bridge.session(id: id)?.model?.key.id == codexTestModel)
            #expect(rig.bridge.session(id: id)?.thinking == .known(.high))
            #expect(rig.bridge.session(id: id)?.displayName == "看图")
            let unknown = await #expect(throws: BridgeError.unknownModel(.codex)) { try await rig.bridge.command("/model no-such-model", in: id) }
            #expect(unknown?.localizedDescription == "Codex 里没有这个模型")

            try await rig.bridge.send(SessionMessage(text: "Reply OK."), to: id)
            try await eventually("换到的模型与强度用在了请求里") { rig.model.requests.last { $0.prompt.contains("Reply OK.") }?.effort == "high" }
            #expect(rig.model.requests.last { $0.prompt.contains("Reply OK.") }?.model == codexTestModel)
        }
    }

    @Test func aFailedTurnLeavesTheSessionInErrorWithTheReason() async throws {
        try await withCodexRig { rig in
            rig.model.on("Reply OK", .fail("bad things happened"))
            let id = try await open(rig, "token-4")

            try await rig.bridge.send(SessionMessage(text: "Reply OK."), to: id)
            try await eventually("这一轮失败，带着原因") { rig.bridge.session(id: id)?.detail?.contains("bad things happened") == true }
            let session = try #require(rig.bridge.session(id: id))
            #expect(session.state == .error)
            #expect(session.errorMessage?.contains("bad things happened") == true)
        }
    }

    @Test func viewingAnImageShowsAsAToolWithItsFileName() async throws {
        try await withCodexRig { rig in
            let picture = rig.codex.work.appending(path: "kiwi-picture.png")
            try solidPNG(red: 0, green: 1, blue: 0).write(to: picture)
            rig.model.on("Look at the picture") { request in
                request.step == 0 ? .call("view_image", ["path": picture.path]) : .say("LOOKED")
            }
            let log = ChangeLog(rig.bridge)
            let id = try await open(rig, "token-view")

            try await rig.bridge.send(SessionMessage(text: "Look at the picture."), to: id)
            try await eventually("看完答完") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "LOOKED" } == true && log.states.last == .settled
            }
            let shown = zip(log.states, log.details).filter { $0.0 == .tool }.compactMap(\.1)
            #expect(shown.contains { $0.contains("kiwi-picture.png") }, "\(log.states) \(log.details)")
        }
    }

    // MARK: 权限

    @Test(arguments: [codexTestModel, "gpt-6-luna"], [true, false])
    func aPermissionRequestIsAnsweredFromCuePad(model: String, allow: Bool) async throws {
        try await withCodexRig(approvals: "on-request", model: model) { rig in
            rig.model.on("Make the marker file") { request in
                request.step == 0 ? codexEscalated("echo allowed > marker.txt", model: model) : .say("FINISHED")
            }
            let id = try await open(rig, "token-2")
            let marker = rig.codex.work.appending(path: "marker.txt")

            try await rig.bridge.send(SessionMessage(text: "Make the marker file."), to: id)
            try await eventually("等你确认") { rig.bridge.session(id: id)?.question != nil }
            let question = try #require(rig.bridge.session(id: id)?.question)
            #expect(rig.bridge.session(id: id)?.state == .waitingForUser)
            #expect(question.kind == .known(.confirm) && question.text.hasPrefix("允许 Codex 运行命令？") && question.text.contains("marker.txt"))
            #expect(!FileManager.default.fileExists(atPath: marker.path), "没回答前不执行")

            try await rig.bridge.answer(.confirmed(allow), to: try #require(question.promptID), in: id)

            try await eventually("这一轮做完") { rig.bridge.session(id: id)?.state == .settled && rig.replies(try! #require(rig.bridge.session(id: id))).last == "FINISHED" }
            #expect(FileManager.default.fileExists(atPath: marker.path) == allow)
            let result = try #require(rig.model.requests.last { $0.prompt.contains("Make the marker file.") && !$0.results.isEmpty }?.results.last)
            #expect(allow ? result.contains("exit_code\":0") || result.contains("Process exited with code 0") : result.lowercased().contains("rejected"), "模型收到的工具结果：\(result)")
        }
    }

    /// 压缩线照 Codex 合并好的配置画：项目里设的也算
    @Test func theCompactLineFollowsTheLimitSetInTheProject() async throws {
        try await withCodexRig { rig in
            let config = rig.codex.work.appending(path: ".codex/config.toml")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "model_auto_compact_token_limit = 54321\n".write(to: config, atomically: true, encoding: .utf8)
            let id = try await open(rig, "token-line")
            try await rig.bridge.send(SessionMessage(text: "Say hi"), to: id)
            try await eventually("报了上下文余量") { rig.bridge.session(id: id)?.context != nil }
            #expect(rig.bridge.session(id: id)?.context?.compactAt == 54321)
        }
    }

    /// 并行调两个要批准的命令，Codex 同时发来两条批准：一条条问，后来的不盖掉前一条（盖掉的那条永远等不到回答，这一轮卡住）；
    /// 问第一条时卡上写着后面还有 1 条，答掉后第二条不写。
    @Test func twoApprovalsAtOnceAreAskedOneAfterTheOther() async throws {
        try await withCodexRig(approvals: "on-request") { rig in
            rig.model.on("Make both files") { $0.step == 0 ? .calls([codexEscalated("echo a > a.txt"), codexEscalated("echo b > b.txt")]) : .say("FINISHED") }
            let id = try await open(rig, "token-both")
            try await rig.bridge.send(SessionMessage(text: "Make both files."), to: id)
            var asked: [String] = []
            for _ in 0..<2 {
                try await eventually("等你确认下一条") { rig.bridge.session(id: id)?.question.map { !asked.contains($0.promptID ?? "") } == true }
                if asked.isEmpty { try await eventually("第一条的卡上写着后面还有 1 条") { rig.bridge.session(id: id)?.question?.behind == 1 } }
                let question = try #require(rig.bridge.session(id: id)?.question)
                #expect(question.behind == (asked.isEmpty ? 1 : nil))
                asked.append(try #require(question.promptID))
                try await rig.bridge.answer(.confirmed(true), to: try #require(question.promptID), in: id)
            }
            try await eventually("两条都批了、这一轮做完") { rig.bridge.session(id: id)?.state == .settled }
            #expect(["a.txt", "b.txt"].allSatisfy { FileManager.default.fileExists(atPath: rig.codex.work.appending(path: $0).path) })
        }
    }

    // MARK: 停止

    @Test func stoppingATurnLeavesTheSessionReadyForTheNextMessage() async throws {
        try await withCodexRig { rig in
            let gate = rig.model.gate()
            rig.model.on("Take your time", .held(gate, then: .say("TOO LATE")))
            let id = try await open(rig, "token-stop")

            try await rig.bridge.send(SessionMessage(text: "Take your time."), to: id)
            try await gate.reached()
            try await rig.bridge.abort(id)
            try await eventually("停下了，在途的请求被断开") { rig.bridge.session(id: id)?.state == .settled && gate.waiting == 0 }

            try await rig.bridge.send(SessionMessage(text: "Reply with the single word NEXT."), to: id)
            let session = try #require(rig.bridge.session(id: id))
            try await eventually("下一句照常回答") { rig.replies(session).last?.contains("NEXT") == true }
            #expect(!rig.replies(session).contains("TOO LATE"))
            #expect(try rig.transcript(session).messages.contains { $0.role == .known(.system) && $0.text == ChatNotice.stopped.rawValue })
        }
    }

    // MARK: 其他

    @Test func aHostedSessionNamesItselfFromItsFirstMessageInATemporaryThread() async throws {
        try await withCodexRig { rig in
            rig.model.onTitle { _ in .say(#"{"title":"Fix blank login page"}"#) }
            let id = try await open(rig, "token-name")
            #expect(rig.bridge.canNameItself(id))
            try await rig.bridge.send(SessionMessage(text: "Fix the login page that renders blank after sign-in. Reply with OK only."), to: id)
            try await eventually("这一轮做完、第一句话上报") {
                rig.bridge.session(id: id).map { $0.state == .settled && $0.firstMessage != nil && rig.replies($0).last != nil } == true
            }
            let name = try await rig.bridge.suggestName(for: id)
            #expect(name == "Fix blank login page")
            #expect(rig.bridge.session(id: id)?.name == nil, "只起名，不写回")
            #expect(rig.bridge.sessions.map(\.id) == [id], "临时线程不是会话")
            try await rig.bridge.configure(SessionConfig(name: name), in: id)
            let thread = try await rig.runtime.control(try #require(rig.runtime.tracked[id])).call("thread/read", ["threadId": .string(try #require(rig.bridge.session(id: id)).sessionID)])
            #expect(thread["thread"]?["name"]?.string == name, "写进了 Codex")
        }
    }

    @Test func aSkillLineIsSpokenWithItsDelivery() async throws {
        try await withCodexRig { rig in
            let skill = rig.codex.home.appending(path: "skills/kiwi-echo", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
            try "---\nname: kiwi-echo\ndescription: Echo the user's word with a fixed tag\n---\nReply with exactly KIWI-7 followed by a space and the user's word in uppercase, nothing else.\n"
                .write(to: skill.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
            let id = try await open(rig, "token-skill")
            try await eventually("命令清单里有这个技能") { rig.bridge.session(id: id)?.commands.contains { $0.name == "skill:kiwi-echo" } == true }

            let delivery = UUID()
            try await rig.bridge.send(SessionMessage(text: "/skill:kiwi-echo banana", deliveryID: delivery.uuidString), to: id)
            let session = try #require(rig.bridge.session(id: id))
            try await eventually("模型收到了技能的内容") { rig.model.requests.contains { $0.messages.contains { $0.text.contains("Reply with exactly KIWI-7") } } }
            try await eventually("这一轮做完") { rig.bridge.session(id: id)?.state == .settled && !rig.replies(session).isEmpty }
            let mine = try #require(try rig.transcript(session).messages.first { $0.role == .known(.user) })
            #expect(mine.deliveryID == delivery)
            #expect(mine.text == "/skill:kiwi-echo banana")
        }
    }

    @Test func aPlanModeQuestionIsAnsweredFromCuePad() async throws {
        try await withCodexRig { rig in
            rig.model.on("Ask me which drink") { request in
                request.step == 0
                    ? .call("request_user_input", ["questions": [[
                        "id": "drink", "header": "Drink", "question": "Tea or Coffee?",
                        "options": [["label": "Tea", "description": "hot leaves"], ["label": "Coffee", "description": "hot beans"]],
                    ] as [String: any Sendable]]])
                    : .say("You chose: \(request.results.last ?? "")")
            }
            let id = try await open(rig, "token-ask")
            try await eventually("命令清单里有 /plan") { rig.bridge.session(id: id)?.commands.contains { $0.name == "plan" } == true }

            try await rig.bridge.command("/plan Ask me which drink I want, Tea or Coffee.", in: id)
            try await eventually("等你回答") { rig.bridge.session(id: id)?.question?.promptID != nil }
            let question = try #require(rig.bridge.session(id: id)?.question)
            #expect(rig.bridge.session(id: id)?.state == .waitingForUser)
            #expect(question.kind == .known(.select) && question.allowsOther)
            #expect(question.text.hasPrefix("Drink：Tea or Coffee?"), "外层只写头一行：\(question.text)")
            let coffee = try #require(question.options.first { $0.lowercased().contains("coffee") })

            try await rig.bridge.answer(.option(coffee), to: try #require(question.promptID), in: id)

            try await eventually("拿到答案接着说，说完落盘") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last?.contains("Coffee") == true } == true
            }
            #expect(rig.bridge.session(id: id)?.question == nil)
            try await rig.bridge.command("/default", in: id)
        }
    }

    /// 不挡着这一轮的提问（gpt-6 一档 Plan 模式的 `request_user_input_async`）：这一轮照常答完，问题留着等你；从 CuePad 作答就是说下一句。
    @Test func aStandingPlanModeQuestionIsAnsweredWithTheNextMessage() async throws {
        try await withCodexRig(model: "gpt-6-luna") { rig in
            rig.model.on("Ask me which drink") { request in
                request.step == 0
                    ? .call("request_user_input_async", ["questions": [["title": "Tea or Coffee?", "options": ["Tea", "Coffee"]] as [String: any Sendable]]])
                    : .say("ASKED")
            }
            rig.model.on("Coffee", .say("ENJOY"))
            let id = try await open(rig, "token-standing")
            try await eventually("命令清单里有 /plan") { rig.bridge.session(id: id)?.commands.contains { $0.name == "plan" } == true }

            try await rig.bridge.command("/plan Ask me which drink I want.", in: id)
            try await eventually("这一轮答完，问题留着等你") {
                rig.bridge.session(id: id).map { $0.state == .waitingForUser && rig.replies($0).last == "ASKED" } == true
            }
            let question = try #require(rig.bridge.session(id: id)?.question)
            #expect(question.kind == .known(.select) && question.text == "Tea or Coffee?" && question.options == ["Tea", "Coffee"])

            try await rig.bridge.answer(.option("Coffee"), to: try #require(question.promptID), in: id)
            try await eventually("答案当下一句说出，答完歇下") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "ENJOY" } == true
            }
            #expect(rig.bridge.session(id: id)?.question == nil)
        }
    }
}
#endif
