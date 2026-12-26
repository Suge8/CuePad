#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

@MainActor
@Suite(RealAgents.needs(.opencode), RealAgents.tiered, .timeLimit(.minutes(10)))
struct RealOpenCodeTests {
    func session(_ bridge: Bridge) -> Session? { bridge.sessions.first { $0.agent == .opencode } }

    func withOpenCode(_ body: (OpenCodeSandbox, CueStore, Bridge, OpenCodeRuntime) async throws -> Void) async throws {
        let sandbox = try await OpenCodeSandbox()
        let store = try Fixture().store
        let bridge = Bridge(socketDirectory: sandbox.paths.pi.socketDirectory)
        let runtime = sandbox.runtime(bridge, store)
        let outcome: Result<Void, any Error>
        do {
            try runtime.start()
            try await body(sandbox, store, bridge, runtime)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
            await sandbox.dump(bridge)
        }
        await runtime.stop()()
        try await sandbox.stop()
        try outcome.get()
    }

    func replies(_ store: CueStore, _ sessionID: String) async throws -> [String] {
        try await store.chatMessages(of: sessionID).filter { $0.role == .known(.pi) }.map(\.text)
    }

    @Test(.tags(.smoke)) func aHostedSessionTakesMessagesAnswersAndSettings() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-m", name: nil, model: nil, thinking: nil)
            try await bridge.send(SessionMessage(text: "Reply with exactly the word PONG and nothing else."), to: id)
            try await eventually("答完歇下") {
                guard let live = session(bridge), live.state == .settled, live.model != nil else { return false }
                return try await replies(store, live.sessionID).last?.contains("PONG") == true
            }
            let live = try #require(session(bridge))
            let service = commandLine(of: try #require(sandbox.service).pid)
            #expect(service.contains("/\(OpenCodeSandbox.pinned.name)/\(OpenCodeSandbox.pinned.version)/"), "起的不是钉住的 OpenCode：\(service)")
            #expect(sandbox.model.requests.contains { $0.api == .chat && $0.model == "echo" && $0.prompt.contains("PONG") && !$0.tools.isEmpty }, "假模型没收到那句")
            #expect(live.cwd.resolvingSymlinksInPath() == sandbox.work.resolvingSymlinksInPath())
            #expect(live.model?.key == openCodeTestModel && live.context?.window != nil)
            #expect(live.commands.contains { $0.name == "review" } && live.commands.contains { $0.name == "compact" })
            #expect(try await store.indexedSessions().contains { $0.id == live.sessionID && $0.agent == .opencode })

            let delivery = UUID()
            try await bridge.send(SessionMessage(text: "Reply with exactly the word AGAIN.", deliveryID: delivery.uuidString), to: live.id)
            try await eventually("CuePad 发的那句认得出来，回答也到了") {
                let messages = try await store.chatMessages(of: live.sessionID)
                return messages.contains { $0.deliveryID == delivery } && messages.last { $0.role == .known(.pi) }?.text.contains("AGAIN") == true
            }
            #expect(sandbox.model.requests.contains { $0.prompt.contains("AGAIN") && $0.said.contains { $0.contains("PONG") } }, "第二句请求里该带着前一句")

            try await bridge.configure(SessionConfig(name: "改过的名字"), in: live.id)
            try await eventually("改名到了") { session(bridge)?.displayName == "改过的名字" }
            let thinker = openCodeOtherModel
            try await bridge.configure(SessionConfig(model: thinker, thinking: .high), in: live.id)
            try await eventually("模型与强度换了") { session(bridge)?.model?.key == thinker && session(bridge)?.thinking == .known(.high) }
            let stored = try await sandbox.api("GET", "/api/session/\(live.sessionID)")["data"] as? [String: Any]
            let model = stored?["model"] as? [String: Any]
            #expect(model?["id"] as? String == thinker.id && model?["variant"] as? String == "high" && stored?["title"] as? String == "改过的名字")
            await #expect(throws: BridgeError.unknownModel(.opencode)) {
                try await bridge.configure(SessionConfig(model: ModelKey(provider: openCodeTestModel.provider, id: "no-such-model")), in: live.id)
            }
            await #expect(throws: BridgeError.rejected("unknown_command")) { try await bridge.command("/no-such-command", in: live.id) }
            try await bridge.configure(SessionConfig(model: openCodeTestModel), in: live.id)

            try await bridge.command("/compact", in: live.id)
            try await eventually("压缩上下文留下一行") {
                try await store.chatMessages(of: live.sessionID).contains { $0.text == ChatNotice.compacted.rawValue }
            }
        }
    }

    /// 同 `RealHostedTurnTests` 的 `yourCompactionIsNotCutOffByCueAndIsNotAnotherStop` 与 `speakingWhileYourCompactionRunsIsARealTurn`
    @Test func yourCompactionIsYoursUntilYouSpeakOrItEnds() async throws {
        try await withOpenCode { sandbox, _, bridge, runtime in
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-c", name: nil, model: nil, thinking: nil), rounds = ChangeLog(bridge)
            try await bridge.send(SessionMessage(text: "Reply with exactly the word PONG.", deliveryID: UUID().uuidString, policy: .cue), to: id)
            try await eventually("Cue 开的一轮答完") { rounds.settles == 1 }
            let rested = try #require(bridge.session(id: id)), summary = sandbox.model.gate()
            defer { summary.openForever() }
            sandbox.model.on("MUST summarize the conversation", .held(summary, then: .say("SUMMARY")))

            try await bridge.command("/compact", opener: TurnOpener(delivery: UUID(), cue: false), in: id)
            await #expect(throws: BridgeError.rejected(.userTurn)) { try await bridge.send(SessionMessage(text: "CUE-NEXT", policy: .cue), to: id) }
            try await summary.reached()
            let said = SessionMessage(text: "SPOKE-HALFWAY", deliveryID: UUID().uuidString)
            try await bridge.send(said, to: id)
            try await eventually("压到一半他说的那句答完") { rounds.settles == 2 }
            let spoke = try #require(bridge.session(id: id))
            #expect(spoke.turnOpener == said.opener && spoke.stateSince > rested.stateSince)

            for _ in 1...2 { try await bridge.command("/compact", opener: TurnOpener(delivery: UUID(), cue: false), in: id) }
            summary.openForever()
            try await eventually("压完歇下") { rounds.settles == 3 }
            let after = try #require(bridge.session(id: id))
            #expect(after.turnOpener == spoke.turnOpener && after.stateSince == spoke.stateSince)
        }
    }

    /// 新用户接入的第一步：问一次就认出能用、报出模型。服务刚起时头一回问模型表它先答空表，这时不能记成没登录；
    /// 一个模型都没有（没连提供方、免费模型关着）才是没登录。
    @Test(.tags(.smoke), arguments: [true, false]) func theFirstProbeTellsUsableFromNotLoggedIn(withProvider: Bool) async throws {
        let sandbox = try await OpenCodeSandbox()
        if !withProvider {
            try Data("{}".utf8).write(to: sandbox.paths.home(of: .opencode).appending(path: "opencode.json"))
        }
        let integration = AgentIntegration(paths: sandbox.paths, locate: { OpenCodeSandbox.pinned.locator })
        let found = await integration.probe(.opencode, await integration.status(of: .opencode))
        try await sandbox.stop()
        if withProvider {
            #expect(found.problem == nil, "\(found)")
            #expect(Set(found.agent?.models.map(\.key) ?? []) == [openCodeTestModel, openCodeOtherModel] && found.agent?.model == openCodeTestModel)
            #expect(found.agent?.runsFree == false)
        } else {
            #expect(found == .unusable(MacAgentProblem(kind: .opencode, reason: .notLoggedIn)))
        }
    }

    @Test func withoutAnyLoginTheProbeSaysOpenCodeRunsOnItsFreeModel() async throws {
        let sandbox = try await OpenCodeSandbox(freeModels: true)
        try Data("{}".utf8).write(to: sandbox.paths.home(of: .opencode).appending(path: "opencode.json"))
        let integration = AgentIntegration(paths: sandbox.paths, locate: { OpenCodeSandbox.pinned.locator })
        let found = await integration.probe(.opencode, await integration.status(of: .opencode))
        try await sandbox.stop()
        #expect(found.agent?.runsFree == true, "\(found)")
    }

    @Test(arguments: [true, false]) func aCommandThatNeedsPermissionRunsWhenAllowedAndNotWhenDeclined(allow: Bool) async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            let file = allow ? "approved.txt" : "declined.txt"
            sandbox.model.on("Run the permission command", .call("shell", ["command": "touch \(file)", "description": "Run the requested command"]), .say("DONE"))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-p", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await sandbox.api("PATCH", "/api/session/\(sessionID)", ["permissions": [["action": "shell", "resource": "*", "effect": "ask"]]])
            try await bridge.send(SessionMessage(text: "Run the permission command"), to: id)
            try await eventually("在等你确认这条命令") { session(bridge)?.question?.isAnswerable == true }
            let question = try #require(session(bridge)?.question)
            #expect(session(bridge)?.state == .waitingForUser && question.text.contains("touch \(file)"))
            #expect(question.text.hasPrefix("允许 OpenCode 使用 shell？"), "四家同一句式：\(question.text)")
            let asked = sandbox.model.requests.count
            try await bridge.answer(allow ? .option(question.options[0]) : .confirmed(false), to: try #require(question.promptID), in: id)

            try await eventually("答了之后这一轮做完") {
                let messages = try await store.chatMessages(of: sessionID)
                return session(bridge)?.state == .settled && messages.last.map { allow ? $0.role == .known(.pi) && $0.text.contains("DONE") : $0.text == "已拒绝" } == true
            }
            #expect(FileManager.default.fileExists(atPath: sandbox.work.appending(path: file).path) == allow)
            #expect(allow ? sandbox.model.requests.count > asked : sandbox.model.requests.count == asked)
        }
    }

    @Test func aStoppedRoundLeavesAStoppedLineAndTheNextMessageIsAnswered() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            sandbox.model.on("Run the slow command", .call("shell", ["command": "sleep 30", "description": "Run the requested command"]), .say("SLEPT"))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-s", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await bridge.send(SessionMessage(text: "Run the slow command"), to: id)
            // 停在跑工具的那一步（它带着 aborted 的错误结束），不是还没开始的时候
            try await eventually("在跑命令") { session(bridge)?.state == .tool }
            try await bridge.abort(id)
            try await eventually("停下了，对话里留下'已停止'") {
                let messages = try await store.chatMessages(of: sessionID)
                return session(bridge)?.state == .settled && messages.map { "\($0.role.rawValue):\($0.text)" }.suffix(1) == ["system:已停止"]
            }

            try await bridge.send(SessionMessage(text: "Reply with exactly the word NEXT."), to: id)
            try await eventually("停下之后说的那句得到回答") { try await replies(store, sessionID).last?.contains("NEXT") == true && session(bridge)?.state == .settled }
        }
    }

    @Test func aTurnWaitingForYouIsStopped() async throws {
        try await withOpenCode { sandbox, _, bridge, runtime in
            sandbox.model.on("Run the permission command", .call("shell", ["command": "touch asked.txt", "description": "Run the requested command"]), .say("DONE"))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-s", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await sandbox.api("PATCH", "/api/session/\(sessionID)", ["permissions": [["action": "shell", "resource": "*", "effect": "ask"]]])
            try await bridge.send(SessionMessage(text: "Run the permission command"), to: id)
            try await eventually("在等你确认这条命令") { bridge.session(id: id)?.state == .waitingForUser }

            try await bridge.abort(id)
            try await eventually("停下了，那一问收起") { bridge.session(id: id).map { $0.state == .settled && $0.question == nil } == true }
        }
    }

    @Test func aMessageWhileBusyStopsTheRoundAndStartsANewOne() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            sandbox.model.on("Run the slow command", .call("shell", ["command": "sleep 60", "description": "Run the requested command"]), .say("SLEPT"))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-q", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await bridge.send(SessionMessage(text: "Run the slow command"), to: id)
            try await eventually("在跑命令") { session(bridge)?.state.isWorking == true }
            let delivery = UUID()
            let log = ChangeLog(bridge)
            try await bridge.send(SessionMessage(text: "Now: what is 6+6", deliveryID: delivery.uuidString), to: id)

            try await eventually("这句开的一轮答完") {
                let messages = try await store.chatMessages(of: sessionID)
                return session(bridge)?.state == .settled && log.settles > 0 && messages.last?.role == .known(.pi)
                    && messages.contains { $0.deliveryID == delivery }
            }
            #expect(log.settles == 1, "\(log.states)")
            let messages = try await store.chatMessages(of: sessionID)
            #expect(messages.filter { $0.role == .known(.user) }.map(\.text).last?.contains("Now") == true)
            let now = try #require(messages.firstIndex { $0.deliveryID == delivery })
            #expect(messages[..<now].contains { $0.text == ChatNotice.stopped.rawValue }, "被停下的那一轮留了一行已停止")
            #expect(!messages[..<now].contains { $0.role == .known(.pi) }, "被停下的那一轮没有回答")
            #expect(messages.map(\.seq) == messages.map(\.seq).sorted())
        }
    }

    @Test(arguments: ["end on open", "stop on first message", "end on first message"])
    func stoppingOrEndingRightAwayDoesNotWaitOutTheStopLimit(_ moment: String) async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            sandbox.model.on("Run the slow command", .call("shell", ["command": "sleep 30", "description": "Run the requested command"]), .say("SLEPT"))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-now", name: nil, model: nil, thinking: nil)
            if moment != "end on open" { try await bridge.send(SessionMessage(text: "Run the slow command"), to: id) }
            let began = ContinuousClock.now
            if moment == "stop on first message" {
                try await bridge.abort(id)
                try await eventually("停下了") { session(bridge)?.state == .settled }
            } else {
                try await bridge.end(id)
                #expect(bridge.session(id: id) == nil)
            }
            let took = began.duration(to: .now)
            #expect(took < .seconds(10), "用了 \(took)")
        }
    }

    @Test func endingABusySessionStopsTheRoundFirst() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            sandbox.model.on("Run the slow command", .call("shell", ["command": "sleep 30", "description": "Run the requested command"]), .say("SLEPT"))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-e", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await bridge.send(SessionMessage(text: "Run the slow command"), to: id)
            try await eventually("在跑命令") { session(bridge)?.state == .tool }
            try await bridge.end(id)
            #expect(bridge.session(id: id) == nil)
            try await eventually("对话里留下'已停止'") {
                try await store.chatMessages(of: sessionID).map { "\($0.role.rawValue):\($0.text)" }.suffix(1) == ["system:已停止"]
            }
        }
    }

    /// 审查（12-27）：他在 CuePad 里给睡着的会话选了模型，又从 OpenCode 自己的终端用起它来。在干活就是醒了，以那边为准：
    /// 仍当没醒的话，CuePad 里看不见它在干活，换不成模型时还会把那边正在跑的一轮停掉。
    @Test func aSessionPutToWorkByAnotherClientIsAwakeWhateverModelIsStillPending() async throws {
        try await withOpenCode { sandbox, _, bridge, runtime in
            let id = try await runtime.open(in: sandbox.work, launchToken: "external", name: nil, model: nil, thinking: nil)
            let ref = try #require(bridge.session(id: id)).sessionID
            try await bridge.end(id)
            bridge.hold([ref])
            let log = ChangeLog(bridge), gate = sandbox.model.gate()
            defer { gate.openForever() }
            sandbox.model.on("EXTERNAL", .held(gate, then: .say("EXTERNAL-DONE")))
            try await sandbox.api("POST", "/api/session/\(ref)/prompt", ["text": "EXTERNAL"])
            try await eventually("看得见那边开工了") { bridge.awake(sessionID: ref)?.state.isWorking == true }
            try await eventually("记库的那边也收到它出现") { log.changes.contains { if case .appeared(let s) = $0 { s.sessionID == ref } else { false } } }

            let gone = SessionConfig(model: ModelKey(provider: openCodeTestModel.provider, id: "no-such-model"))
            #expect(try await bridge.wake(ref, as: gone) { throw BridgeError.unsupported } == bridge.awake(sessionID: ref)?.id)
            let active = try await sandbox.api("GET", "/api/session/active")["data"] as? [String: Any]
            #expect(active?[ref] != nil, "那边正在跑的一轮被停掉了")
        }
    }
}
#endif
