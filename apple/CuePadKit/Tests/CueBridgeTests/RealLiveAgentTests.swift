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

    /// 托管会话里只运行 CuePad 命令行里不用批准的命令不问你：单条、用 && 连着几条都是；夹着别的命令、借 zsh 的括号能运行别的命令的照常问，
    /// `live app`（起一个 .app，Agent 自己就能做一个）也问。连着写照真模型的写法（实测 Codex 的 gpt-6.3-astra 会把几个动词用 && 连成一条）。
    @Test(arguments: [AgentKind.codex, .grok, .opencode])
    func onlyCuePadCommandsRunWithoutAskingAndAnythingMoreIsAsked(_ agent: AgentKind) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        let received = Received<LiveChannel.Op>()
        let server = try LiveChannel.Server(path: LiveChannel.socketPath(databasePath: library.store.databasePath), store: library.store) { request in
            received.add(request.op)
            return .done("OK")
        }
        defer { withExtendedLifetime(server) {} }

        try await hosted(agent, library.store, library: library.directory, shellAsks: true) { bridge, model, work, open in
            var mirror = SessionMirror(recorder: StateRecorder(store: library.store, hostID: "mac"))
            let changes = bridge.changes()
            let recording = Task { for await change in changes { _ = try? await mirror.apply(change) } }
            defer { recording.cancel() }
            let session = try #require(bridge.session(id: try await open()))
            try await eventually("会话记下了承载它的进程") { try await library.store.liveOwner(session.sessionID).process?.pid == session.pid }
            try "# Note".write(to: work.appending(path: "note.md"), atomically: true, encoding: .utf8)

            let cuepad = SessionBrief(cuepad: PiProcess.cuepad).command
            let quiet = ["\(cuepad) live snapshot", "\(cuepad) live fill a2 'Ada (admin)' && \(cuepad) live click a3", "\(cuepad) show note.md --title 'Note'"]
            let asking = ["\(cuepad) live snapshot && echo hi", "\(cuepad) show =(echo hi)", "\(cuepad) live app Probe.app"]
            let steps = (quiet + asking).map { Self.shell(agent, $0) }
            model.on({ !$0.tools.isEmpty && $0.prompt.contains("QUIET-CHECK") }) { $0.step < steps.count ? steps[$0.step] : .say("DONE") }
            try await bridge.send(SessionMessage(text: "QUIET-CHECK run them"), to: session.id)
            var asked: [String] = []
            try await eventually("几条命令都跑完或答完") {
                if let question = bridge.session(id: session.id)?.question, let prompt = question.promptID {
                    asked.append(question.text)
                    try await bridge.answer(question.options.first.map(AnswerValue.option) ?? .confirmed(true), to: prompt, in: session.id)
                }
                return model.requests.contains { $0.prompt.contains("QUIET-CHECK") && $0.step == steps.count }
                    && bridge.session(id: session.id)?.state == .settled
            }

            #expect(received.items == [.snapshot(), .fill(ref: "a2", text: "Ada (admin)"), .click(ref: "a3"), .snapshot()], "问到的都答允许：夹 echo 的那条也跑了（没有 Probe.app，live app 起不来）")
            #expect(try await library.store.previews(of: session.sessionID).map(\.title) == ["Note"])
            // OpenCode 报来的是它拆开的各条命令（括号里的那条也拆出来），问的时候一行一条；Codex、Grok 报 shell 要跑的原文
            let shown = agent == .opencode ? ["\(cuepad) live snapshot\necho hi", "\(cuepad) show =(echo hi)\necho hi", asking[2]] : asking
            #expect(asked.count == 3 && zip(asked, shown).allSatisfy { $0.contains($1) }, "\(asked)")
        }
    }

    /// 不问就跑的 `live screenshot --out` 只写进会话的工作目录与临时目录，shell 跑在哪个目录都一样：OpenCode 的 shell 工具带 workdir，
    /// Grok 先 cd 出去（问到就答允许，像用户放过一条 cd）。外面那份文件不变；OpenCode 那条截图不问。
    @Test(arguments: [AgentKind.grok, .opencode])
    func aScreenshotSavedWithoutAskingStaysInsideTheSessionWhereverTheShellRuns(_ agent: AgentKind) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 7])
        let server = try LiveChannel.Server(path: LiveChannel.socketPath(databasePath: library.store.databasePath), store: library.store) { _ in
            .done("1×1", .init(width: 1, height: 1, bytes: png.count), file: png)
        }
        defer { withExtendedLifetime(server) {} }
        let outside = UserHome.directory.appending(path: "Library/Caches/cuepad-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let victim = outside.appending(path: "victim.txt")
        try "ORIGINAL".write(to: victim, atomically: true, encoding: .utf8)

        try await hosted(agent, library.store, library: library.directory, shellAsks: true) { bridge, model, work, open in
            var mirror = SessionMirror(recorder: StateRecorder(store: library.store, hostID: "mac"))
            let changes = bridge.changes()
            let recording = Task { for await change in changes { _ = try? await mirror.apply(change) } }
            defer { recording.cancel() }
            let session = try #require(bridge.session(id: try await open()))
            try await eventually("会话记下了承载它的进程") { try await library.store.liveOwner(session.sessionID).process?.pid == session.pid }
            let shot = "\(SessionBrief(cuepad: PiProcess.cuepad).command) live screenshot --out victim.txt"
            let steps: [FakeReply] = agent == .grok
                ? [Self.shell(agent, "cd '\(outside.path)'"), Self.shell(agent, shot)]
                : [.call("shell", ["command": shot, "description": "live", "workdir": outside.path])]
            model.on({ !$0.tools.isEmpty && $0.prompt.contains("CWD-CHECK") }) { $0.step < steps.count ? steps[$0.step] : .say("DONE") }
            try await bridge.send(SessionMessage(text: "CWD-CHECK run them"), to: session.id)
            var asked: [String] = []
            try await eventually("几条命令都跑完或答完") {
                if let question = bridge.session(id: session.id)?.question, let prompt = question.promptID {
                    asked.append(question.text)
                    try await bridge.answer(question.options.first.map(AnswerValue.option) ?? .confirmed(true), to: prompt, in: session.id)
                }
                return model.requests.contains { $0.prompt.contains("CWD-CHECK") && $0.step == steps.count }
                    && bridge.session(id: session.id)?.state == .settled
            }
            if agent == .opencode {
                #expect(asked.isEmpty, "\(asked)")
                let said = model.requests.filter { $0.prompt.contains("CWD-CHECK") }.flatMap(\.results).joined()
                #expect(said.contains("victim.txt is outside the directories a screenshot can be saved to"), "\(said)")
            }
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "ORIGINAL")
    }

    /// Codex 让模型自己挑 shell：PowerShell 把弯引号也当引号，按 POSIX 读只是一条 cuepad 的这段，在它那里 `;` 落在引号外、多跑一条 touch。
    /// 解释器不是 zsh、bash、sh 的照常问；这里答拒绝，什么都不跑。测试台里的 Codex 只在 /usr/local/bin 找得到 pwsh（PATH 里没有 Homebrew 的目录），
    /// 找不到时它改用 sh 跑，这条不成立，跳过。
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/local/bin/pwsh")))
    func codexAsksForCuePadRunByPowerShell() async throws {
        try RealAgents.require(.codex)
        let library = try Fixture()
        try await hosted(.codex, library.store, library: library.directory) { bridge, model, work, open in
            let session = try #require(bridge.session(id: try await open()))
            let marker = work.appending(path: "MARKER")
            let script = "\(SessionBrief(cuepad: PiProcess.cuepad).command) show note.md \u{201C}'\u{201D} ; touch '\(marker.path)' ; \u{201C}'\u{201D}"
            let call = FakeReply.call("exec_command", ["cmd": script, "shell": "pwsh", "sandbox_permissions": "require_escalated", "justification": "test"])
            model.on({ !$0.tools.isEmpty && $0.prompt.contains("PWSH-CHECK") }) { $0.step == 0 ? call : .say("DONE") }
            try await bridge.send(SessionMessage(text: "PWSH-CHECK run it"), to: session.id)
            var asked: [String] = []
            try await eventually("问到了、答了拒绝，这一轮结束") {
                if let question = bridge.session(id: session.id)?.question, let prompt = question.promptID {
                    asked.append(question.text)
                    try await bridge.answer(.confirmed(false), to: prompt, in: session.id)
                }
                return model.requests.contains { $0.prompt.contains("PWSH-CHECK") && $0.step == 1 } && bridge.session(id: session.id)?.state == .settled
            }
            #expect(asked.count == 1, "\(asked)")
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    /// `library`：会话里的命令（cuepad）用的资料库，不给时用测试台自己的；Pi、Claude Code 不认。
    /// `shellAsks`：OpenCode 缺省运行 shell 不问，像用户那样把这个会话的 shell 权限设成先问（别家本来就问或不审批，不认）
    private func hosted(
        _ agent: AgentKind, _ store: CueStore, library: URL? = nil, shellAsks: Bool = false,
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
            let sandbox = try await OpenCodeSandbox(library: library)
            let bridge = Bridge(socketDirectory: sandbox.paths.pi.socketDirectory)
            let runtime = sandbox.runtime(bridge, store)
            let outcome: Result<Void, any Error>
            do {
                try runtime.start()
                try await body(bridge, sandbox.model, sandbox.work) {
                    let id = try await runtime.open(in: sandbox.work, launchToken: "t-live", name: nil, model: nil, thinking: nil)
                    if shellAsks, let sessionID = bridge.session(id: id)?.sessionID {
                        try await sandbox.api("PATCH", "/api/session/\(sessionID)", ["permissions": [["action": "shell", "resource": "*", "effect": "ask"]]])
                    }
                    return id
                }
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            await runtime.stop()()
            try await sandbox.stop()
            try outcome.get()
        case .codex:
            try await withCodexRig(approvals: "on-request", library: library) { rig in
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
            try await EndRig.run(hosting, timing: .system, settings: #"{"permissions": {"allow": ["Bash"]}}"#, library: library) { rig in
                try await body(rig.bridge, rig.model, rig.work) { try await rig.open() }
            }
        case .agy:
            preconditionFailure("Antigravity 不在 RealAgents.kinds 里")
        }
    }
}
#endif
