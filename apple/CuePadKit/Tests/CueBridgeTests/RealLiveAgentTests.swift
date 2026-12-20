#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CueBridge

@MainActor
@Suite(RealAgents.tiered)
struct RealLiveAgentTests {
    private final class Received<Item: Sendable>: Sendable {
        private let box = Mutex<[Item]>([])
        func add(_ item: Item) { box.withLock { $0.append(item) } }
        var items: [Item] { box.withLock { $0 } }
    }

    private nonisolated static func shell(_ agent: AgentKind, _ command: String) -> FakeReply {
        switch agent {
        case .pi: .call("bash", ["command": command])
        case .claudeCode: .call("Bash", ["command": command, "description": "live"])
        case .codex: codexEscalated(command)
        case .grok: .call("run_terminal_command", ["command": command, "description": "live"])
        case .dsh: .call("bash", ["command": command, "description": "live"])
        case .opencode: .call("shell", ["command": command, "description": "live"])
        case .agy: preconditionFailure("Antigravity 不在 RealAgents.kinds 里")
        }
    }

    @Test(arguments: RealAgents.kinds)
    func theToolCommandOfAHostedSessionOperatesItsOwnLivePreview(_ agent: AgentKind) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        let received = Received<String>()
        let server = try LiveChannel.Server(path: LiveChannel.socketPath(databasePath: library.store.databasePath), store: library.store) { request in
            received.add(request.session)
            return .done("PAGE-OK")
        }
        defer { withExtendedLifetime(server) {} }

        try await hosted(agent, library.store) { bridge, model, work, open in
            var mirror = SessionMirror(recorder: StateRecorder(store: library.store, hostID: "mac"))
            let changes = bridge.changes()
            let recording = Task { for await change in changes { _ = try? await mirror.apply(change) } }
            defer { recording.cancel() }
            let session = try #require(bridge.session(id: try await open()))
            try await eventually("会话记下了承载它的进程") { try await library.store.liveOwner(session.sessionID).process?.pid == session.pid }

            func run(_ name: String) -> (command: String, out: URL, err: URL) {
                let out = work.appending(path: "\(name).out"), err = work.appending(path: "\(name).err")
                let command = "CUEPAD_LIBRARY_DIR='\(library.directory.path)' '\(PiProcess.cuepad.path)' live snapshot > '\(out.path)' 2> '\(err.path)'; echo \"exit=$?\" >> '\(out.path)'"
                return (command, out, err)
            }
            // Codex 的工具命令默认跑在 workspace-write 沙箱里：连不上 CuePad，报错要说清是沙箱、让它申请在沙箱外跑
            let (sandboxed, (command, out, err)) = (run("sandboxed"), run("live"))
            let steps = agent == .codex ? [FakeReply.call("exec_command", ["cmd": sandboxed.command]), Self.shell(agent, command)] : [Self.shell(agent, command)]
            // 只答带工具的那一路：Claude Code 另有不带工具的辅助请求（起标题之类）也带着这句
            model.on({ !$0.tools.isEmpty && $0.prompt.contains("LIVE-CHECK") }) { $0.step < steps.count ? steps[$0.step] : .say("DONE") }
            try await bridge.send(SessionMessage(text: "LIVE-CHECK run it"), to: session.id)
            try await eventually("工具命令跑完") {
                if let ask = bridge.session(id: session.id)?.question, let prompt = ask.promptID {
                    try await bridge.answer(.confirmed(true), to: prompt, in: session.id)
                }
                return (try? String(contentsOf: out, encoding: .utf8))?.contains("exit=") == true
            }
            if agent == .codex {
                let blocked = (try? String(contentsOf: sandboxed.err, encoding: .utf8)) ?? ""
                #expect(blocked.contains("the sandbox won't let this command connect to CuePad"), "\(blocked)")
            }
            let printed = try String(contentsOf: out, encoding: .utf8)
            #expect(printed == "PAGE-OK\nexit=0\n", "\(printed)\n\((try? String(contentsOf: err, encoding: .utf8)) ?? "")")
            #expect(received.items == [session.sessionID])

            let stranger = Process()
            stranger.executableURL = PiProcess.cuepad
            stranger.arguments = ["live", "snapshot"]
            stranger.environment = ["CUEPAD_LIBRARY_DIR": library.directory.path, "CUEPAD_SESSION_ID": session.sessionID]
            let error = Pipe()
            stranger.standardError = error
            #expect(try await stranger.runToExit() == 1)
            let refusal = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(refusal.contains("act only on your own session's live preview"), "\(refusal)")
            #expect(received.items == [session.sessionID])
        }
    }

    /// Codex 的托管会话里，只运行 CuePad 命令行的命令越出沙箱时不问你：单条、用 && 连着几条都是；夹着别的命令、
    /// 或借 zsh 的括号能运行别的命令的照常问。命令照真模型的写法（实测 gpt-6.3-astra 会把几个动词用 && 连成一条）。
    @Test func codexRunsCuePadCommandsOutsideTheSandboxWithoutAskingButAsksForAnythingMore() async throws {
        try RealAgents.require(.codex)
        let library = try Fixture()
        let received = Received<LiveChannel.Op>()
        let server = try LiveChannel.Server(path: LiveChannel.socketPath(databasePath: library.store.databasePath), store: library.store) { request in
            received.add(request.op)
            return .done("OK")
        }
        defer { withExtendedLifetime(server) {} }

        try await withCodexRig(approvals: "on-request", library: library.directory) { rig in
            var mirror = SessionMirror(recorder: StateRecorder(store: library.store, hostID: "mac"))
            let changes = rig.bridge.changes()
            let recording = Task { for await change in changes { _ = try? await mirror.apply(change) } }
            defer { recording.cancel() }
            let id = try await rig.runtime.open(in: rig.codex.work, launchToken: "t-quiet", name: nil, model: nil, thinking: nil)
            let session = try #require(rig.bridge.session(id: id))
            try await eventually("会话记下了承载它的进程") { try await library.store.liveOwner(session.sessionID).process?.pid == session.pid }
            try "# Note".write(to: rig.codex.work.appending(path: "note.md"), atomically: true, encoding: .utf8)

            let cuepad = SessionBrief(cuepad: PiProcess.cuepad).command
            let quiet = ["\(cuepad) live snapshot", "\(cuepad) live fill a2 'Ada (admin)' && \(cuepad) live click a3", "\(cuepad) show note.md --title 'Note'"]
            let asking = ["\(cuepad) live snapshot && echo hi", "\(cuepad) show =(echo hi)"]
            let steps = (quiet + asking).map { codexEscalated($0) }
            rig.model.on("QUIET-CHECK") { $0.step < steps.count ? steps[$0.step] : .say("DONE") }
            try await rig.bridge.send(SessionMessage(text: "QUIET-CHECK run them"), to: id)
            var asked: [String] = []
            try await eventually("几条命令都跑完或答完") {
                if let question = rig.bridge.session(id: id)?.question, let prompt = question.promptID {
                    asked.append(question.text)
                    try await rig.bridge.answer(.confirmed(false), to: prompt, in: id)
                }
                return rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "DONE" } == true
            }

            #expect(received.items == [.snapshot(), .fill(ref: "a2", text: "Ada (admin)"), .click(ref: "a3")])
            #expect(try await library.store.previews(of: session.sessionID).map(\.title) == ["Note"])
            #expect(asked.count == 2 && zip(asked, asking).allSatisfy { $0.contains($1) }, "\(asked)")
        }
    }

    private func hosted(
        _ agent: AgentKind, _ store: CueStore,
        _ body: (Bridge, FakeModel, URL, () async throws -> Session.ID) async throws -> Void
    ) async throws {
        switch agent {
        case .pi:
            let pi = try await PiProcess()
            let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
            defer { bridge.stop(); pi.stop() }
            try bridge.start()
            let host = PiRuntime(
                bridge: bridge, paths: AgentPaths(pi: pi.paths), brief: SessionBrief(cuepad: PiProcess.cuepad), pi: { pinnedPi.executable },
                idleLimit: .seconds(120), timing: noDeadline)
            host.start()
            defer { stopHostedProcesses(bridge) }
            try await body(bridge, pi.model, pi.cwd) { try await host.open(in: pi.cwd, launchToken: "t-live", name: nil, model: nil, thinking: nil) }
        case .opencode:
            let sandbox = try await OpenCodeSandbox()
            let bridge = Bridge(socketDirectory: sandbox.paths.pi.socketDirectory)
            let runtime = sandbox.runtime(bridge, store)
            let outcome: Result<Void, any Error>
            do {
                try runtime.start()
                try await body(bridge, sandbox.model, sandbox.work) {
                    try await runtime.open(in: sandbox.work, launchToken: "t-live", name: nil, model: nil, thinking: nil)
                }
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            await runtime.stop()()
            try await sandbox.stop()
            try outcome.get()
        case .codex:
            try await withCodexRig(approvals: "on-request") { rig in
                try await body(rig.bridge, rig.model, rig.codex.work) {
                    try await rig.runtime.open(in: rig.codex.work, launchToken: "t-live", name: nil, model: nil, thinking: nil)
                }
            }
        case .claudeCode, .grok, .dsh:
            let hosting: Hosting = switch agent {
            case .claudeCode: .claude
            case .grok: .grok
            default: .dsh
            }
            try await EndRig.run(hosting, timing: .system, settings: #"{"permissions": {"allow": ["Bash"]}}"#) { rig in
                try await body(rig.bridge, rig.model, rig.work) { try await rig.open() }
            }
        case .agy:
            preconditionFailure("Antigravity 不在 RealAgents.kinds 里")
        }
    }
}
#endif
