#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

@MainActor
@Suite(RealAgents.needs(.grok), RealAgents.tiered)
struct RealGrokTests {
    @Test func aHostedSessionTakesAMessageWithAnImageAndIsConfigured() async throws {
        try await withGrokRig { rig in
            let log = ChangeLog(rig.bridge)
            let id = try await rig.open("token-1")

            let opened = try #require(rig.bridge.session(id: id))
            #expect(opened.agent == .grok && opened.launchToken == "token-1")
            #expect(rig.runsPinnedGrok(id))
            let delivery = UUID()
            let message = SessionMessage(text: "What color is this image? Answer with one lowercase word.", images: [MessageImage(mimeType: "image/png", data: redPNG)], deliveryID: delivery.uuidString)
            try await rig.bridge.send(message, to: id)
            try await eventually("这一轮做完、报了上下文余量、回答落盘") {
                log.states.contains(.thinking) && rig.bridge.session(id: id).map {
                    $0.state == .settled && $0.context?.window ?? 0 > 0 && rig.replies($0).last?.lowercased().contains("red") == true
                } == true
            }

            let request = try #require(rig.asked("What color is this image?").last)
            #expect(request.api == .responses && request.images.first?.hasPrefix("image/png:") == true, "\(request.images)")
            let session = try #require(rig.bridge.session(id: id))
            let mine = try #require(try rig.transcript(session).messages.first { $0.role == .known(.user) })
            #expect(mine.deliveryID == delivery)
            #expect(mine.text.hasPrefix("What color is this image?") && mine.text.contains("![](cuepad://file/"))

            let other = try #require(session.availableModels.first { $0.key.id != session.model?.key.id })
            try await rig.bridge.configure(SessionConfig(model: other.key, thinking: .high, name: "看图"), in: id)
            #expect(rig.bridge.session(id: id)?.model?.key == other.key)
            #expect(rig.bridge.session(id: id)?.thinking == .known(.high))
            #expect(rig.bridge.session(id: id)?.displayName == "看图")
            let unknown = await #expect(throws: BridgeError.unknownModel(.grok)) {
                try await rig.bridge.configure(SessionConfig(model: ModelKey(provider: AgentKind.grok.rawValue, id: "no-such-model")), in: id)
            }
            #expect(unknown?.localizedDescription == "Grok Build 里没有这个模型")
        }
    }

    /// 做的每一步照别家一样显示：跑了什么命令、读改了哪个文件，不是 Grok 自己的工具名；放预览的那一步不列
    @Test func itsStepsShowTheCommandAndTheFiles() async throws {
        try await withGrokRig { rig in
            let file = rig.work.appending(path: "a.txt")
            try "one\ntwo\n".write(to: file, atomically: true, encoding: .utf8)
            let steps: [FakeReply] = [
                .call("run_terminal_command", ["command": "echo hello", "description": "greet"]),
                .call("read_file", ["target_file": file.path]),
                .call("grep", ["pattern": "two", "path": rig.work.path]),
                .call("search_replace", ["file_path": file.path, "old_string": "two", "new_string": "2\n3"]),
                .call("run_terminal_command", ["command": "\(PiProcess.cuepad.path) show missing.md", "description": "preview"]),
            ]
            rig.model.on({ !$0.tools.isEmpty && $0.prompt.contains("STEPS") }) { $0.step < steps.count ? steps[$0.step] : .say("DONE") }
            let log = ChangeLog(rig.bridge)
            let id = try await rig.open("token-steps")
            try await rig.bridge.send(SessionMessage(text: "STEPS"), to: id)
            try await eventually("做完、落盘") {
                if let asked = rig.bridge.session(id: id)?.question?.promptID { try await rig.bridge.answer(.confirmed(true), to: asked, in: id) }
                return rig.replied("DONE", in: id)
            }

            let session = try #require(rig.bridge.session(id: id))
            let items = try #require(try rig.transcript(session).messages.last?.tools?.items)
            #expect(items.map(\.kind) == [.command, .read, .search, .edit], "\(items)")
            #expect(items.map(\.target) == ["echo hello", "a.txt", "two", "a.txt"], "\(items)")
            #expect(items.last?.added == 2 && items.last?.removed == 1)
            let running = log.details.compactMap(\.self).map { $0.components(separatedBy: SessionState.detailSeparator) }
            #expect(running.contains { Tools.Kind(tool: $0[0]) == .command && $0.last == "echo hello" }, "\(running)")
            #expect(running.contains { Tools.Kind(tool: $0[0]) == .read && $0.last == "a.txt" }, "\(running)")
        }
    }

    /// 斜杠命令在 Grok 那边都是一轮：它自己就办完的（/compact、/context，印一段字的 /session-info）不算他开的，不然压缩一下就重开了做完的事；
    /// 模型或派出的子代理干了活的（/goal）才算
    @Test func aCommandOpensTheTurnOnlyWhenItPutsAModelToWork() async throws {
        try await withGrokRig { rig in
            let id = try await rig.open("token-commands")
            var last = TurnOpener(delivery: UUID(), cue: false)
            try await rig.bridge.send(SessionMessage(text: "Reply with exactly the word PONG.", deliveryID: last.delivery.uuidString), to: id)
            try await eventually("答完，命令清单也到了") { rig.bridge.session(id: id).map { $0.state == .settled && !$0.commands.isEmpty } == true }
            for (line, opens) in [("/compact", false), ("/context", false), ("/session-info", false), ("/goal Reply with exactly the word DONE.", true), ("/compact", false)] {
                let opener = TurnOpener(delivery: UUID(), cue: false)
                try await rig.bridge.command(line, opener: opener, in: id)
                try await eventually("\(line) 办完歇下") { rig.bridge.session(id: id)?.state == .settled }
                if opens { last = opener }
                #expect(rig.bridge.session(id: id)?.turnOpener == last, "\(line)")
            }
        }
    }

    @Test func aRunningTurnIsAborted() async throws {
        try await withGrokRig { rig in
            let gate = rig.model.gate()
            rig.model.on({ $0.prompt.contains("numbers from 1 to 400") }) { _ in .stream(["1\n", "2\n", "3\n"], until: gate) }
            let id = try await rig.open("token-3")
            try await rig.bridge.send(SessionMessage(text: "Write the numbers from 1 to 400, one per line."), to: id)
            try await gate.reached()
            try await eventually("在说") { rig.bridge.session(id: id)?.state == .thinking && rig.bridge.slots.first { $0.id == id }?.draft != nil }

            try await rig.bridge.abort(id)
            try await eventually("停下歇着") { rig.bridge.session(id: id)?.state == .settled }
            try await rig.bridge.send(SessionMessage(text: "Reply with the single word NEXT."), to: id)
            try await eventually("接着回答了") { rig.replied("NEXT", in: id) }
        }
    }

    @Test func aSessionStillOpenInATerminalIsNotResumedUntilItExits() async throws {
        try await withGrokRig { rig in
            let id = try await rig.open("token-5")
            try await rig.bridge.send(SessionMessage(text: "Remember the word PAPAYA. Reply with only OK."), to: id)
            try await eventually("记下了") { rig.replied("OK", in: id) && rig.bridge.session(id: id)?.state == .settled }
            let session = try #require(rig.bridge.session(id: id))
            let indexed = IndexedSession(
                id: session.sessionID, path: try #require(session.sessionFile).path, cwd: rig.work.path, lastActivityAt: .now, agent: .grok)
            try await rig.bridge.end(id)
            try await eventually("下线") { rig.bridge.session(id: id) == nil }

            let terminal = try await rig.terminal(resuming: session.sessionID)
            do {
                try await eventually("终端里开着") { GrokRuntime.openSessions(in: rig.home).contains(session.sessionID) }
                await #expect(throws: AgentRuntimeError.openElsewhere) { try await rig.runtime.resume(indexed) }
                #expect(rig.bridge.session(sessionID: session.sessionID) == nil)
            } catch {
                await terminal.stop()
                throw error
            }
            await terminal.stop()
            // `script` 把 Grok 放在自己的会话里：它走了伪终端才挂断，Grok 随后才退出
            try await eventually("终端里退出了") { !GrokRuntime.openSessions(in: rig.home).contains(session.sessionID) }

            let resumed = try await rig.runtime.resume(indexed)
            #expect(rig.bridge.session(id: resumed)?.sessionID == session.sessionID)
        }
    }
}
#endif
