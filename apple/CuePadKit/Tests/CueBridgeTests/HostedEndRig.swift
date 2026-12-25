#if os(macOS)
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Testing
@testable import CueBridge

enum Hosting: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case claude, codex, grok, dsh

    var testDescription: String { rawValue }

    var pinned: PinnedAgent {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .grok: .grok
        case .dsh: .dsh
        }
    }

    fileprivate var hostedLaunch: String {
        switch self {
        case .claude: #"[ "$1" != agents ]"#
        case .codex, .grok, .dsh: "true"
        }
    }

    static var uncovered: String? { allCases.lazy.compactMap(\.pinned.uncovered).first }
}

@MainActor
final class EndRig {
    let hosting: Hosting
    private let idle: ManualTiming
    private static let idleLimit: Duration = .seconds(60)
    let model: FakeModel
    let bridge: Bridge
    private(set) var runtime: any AgentRuntime
    private var makeRuntime: (() throws -> any AgentRuntime)?
    let work: URL
    let wrapper: URL
    private let root: URL
    private let modelKey: ModelKey?
    private let claude: ClaudeTestbed?

    /// `library`：会话里的命令（cuepad）用的资料库；Claude Code 的测试台不认
    static func run(
        _ hosting: Hosting, timing: Timing, settings: String? = nil, library: URL? = nil, _ body: (EndRig) async throws -> Void
    ) async throws {
        let rig = try await EndRig(hosting, timing: timing, settings: settings, library: library)
        do { try await body(rig) } catch {
            await rig.stop()
            throw error
        }
        await rig.stop()
    }

    private init(_ hosting: Hosting, timing: Timing, settings: String?, library: URL?) async throws {
        self.hosting = hosting
        let idle = ManualTiming()
        self.idle = idle
        try hosting.pinned.require()
        let script = """
            dir=${0%/*}
            \(hosting.hostedLaunch) || exec "$REAL" "$@"
            for p in $(cat "$dir/launched" 2>/dev/null); do kill -0 "$p" 2>/dev/null && echo "$p" >> "$dir/overlap"; done
            echo $$ >> "$dir/launched"
            if [ -e "$dir/stubborn" ]; then trap '' TERM; "$REAL" "$@"; : > "$dir/eof.$$"; exec sleep 600; fi
            if [ -e "$dir/late-refusal" ]; then "$REAL" "$@" | /usr/bin/python3 -I -u -c "$(cat "$dir/late-refusal")"; exit; fi
            if [ -e "$dir/slow" ]; then "$REAL" "$@"; s=$?; : > "$dir/eof.$$"; sleep 3; exit $s; fi
            exec "$REAL" "$@"
            """
        if hosting == .claude {
            let testbed = try await ClaudeTestbed(
                settings: settings, idleLimit: Self.idleLimit, wrapper: script, timing: timing, bridgeTiming: idle.timing)
            try testbed.startConnected()
            (claude, root, model, bridge, runtime, work, wrapper, modelKey) =
                (testbed, testbed.root, testbed.model, testbed.bridge, testbed.runtime, testbed.work, testbed.wrapperDirectory, nil)
            return
        }
        claude = nil
        root = try makeTempDirectory().resolvingSymlinksInPath()
        model = try await FakeModel()
        work = root.appending(path: "work", directoryHint: .isDirectory)
        wrapper = root.appending(path: "wrapper", directoryHint: .isDirectory)
        for name in ["work", "user", "home"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        try TestScript.install(
            "#!/bin/sh\n. \"$0.env\"\n\(script)\n", at: wrapper.appending(path: hosting.pinned.command),
            variables: ["REAL": hosting.pinned.executable.path])
        let sockets = root.appending(path: "s", directoryHint: .isDirectory)
        let pi = PiPaths(agentDirectory: root.appending(path: "pi"), socketDirectory: sockets)
        let executable = wrapper.appending(path: hosting.pinned.command)
        let locator = ExecutableLocator(searchDirectories: [wrapper, hosting.pinned.bin])
        let bridge = Bridge(socketDirectory: sockets, hostedIdle: Self.idleLimit, timing: idle.timing)
        self.bridge = bridge
        try bridge.start()
        let commands = library.map { ["CUEPAD_LIBRARY_DIR": $0.path] } ?? [:]
        switch hosting {
        case .codex:
            let home = root.appending(path: "codex", directoryHint: .isDirectory)
            try Self.configureCodex(home: home, model: model, work: work)
            let environment = hosting.pinned.environment(home: root.appending(path: "user"), [
                "CODEX_HOME": home.path, "CUEPAD_PI_SOCKET_DIR": sockets.path, "CUEPAD_FAKE_MODEL_KEY": "fake",
                "XDG_CONFIG_HOME": root.appending(path: "xdg/config").path, "XDG_STATE_HOME": root.appending(path: "xdg/state").path,
            ].merging(commands) { $1 })
            makeRuntime = { [bridge] in
                let codex = CodexRuntime(
                    bridge: bridge, paths: AgentPaths(pi: pi, environment: environment), brief: SessionBrief(cuepad: PiProcess.cuepad), codex: { executable }, locate: { locator }, timing: timing)
                try codex.start()
                return codex
            }
            modelKey = nil
        case .grok:
            let home = root.appending(path: "grok", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let environment = [
                "HOME": root.appending(path: "user").path, "GROK_HOME": home.path, "GROK_XAI_API_BASE_URL": "\(model.baseURL)/v1",
                "XAI_API_KEY": "fake-xai-key", "GROK_AUTH_PATH": home.appending(path: "no-login.json").path, "GROK_DISABLE_AUTOUPDATER": "1",
                "NO_PROXY": "127.0.0.1,localhost", "no_proxy": "127.0.0.1,localhost", "CUEPAD_PI_SOCKET_DIR": sockets.path,
            ].merging(commands) { $1 }
            makeRuntime = { [bridge] in
                let grok = GrokRuntime(
                    bridge: bridge, paths: AgentPaths(pi: pi, environment: environment), brief: SessionBrief(cuepad: PiProcess.cuepad), grok: { executable }, locate: { locator },
                    timing: timing)
                try grok.start()
                return grok
            }
            modelKey = nil
        default:
            let environment = hosting.pinned.environment(home: root.appending(path: "home"), [
                "DSH_HOME": root.appending(path: "dsh").path, "DEEPSEEK_API_KEY": "fake-key", "DEEPSEEK_BASE_URL": model.baseURL,
                "DEEPSEEK_SEARCH_BASE_URL": model.baseURL, "DSH_TELEMETRY_DISABLED": "1",
            ].merging(commands) { $1 })
            makeRuntime = { [bridge] in
                DshRuntime(bridge: bridge, paths: AgentPaths(pi: pi, environment: environment), brief: SessionBrief(cuepad: PiProcess.cuepad), dsh: { executable }, locate: { locator }, timing: timing)
            }
            modelKey = ModelKey(provider: "deepseek-official", id: "deepseek-flash")
        }
        runtime = try makeRuntime!()
    }

    func restartRuntime() async throws -> Bool {
        guard let makeRuntime else { return false }
        await runtime.stop()()
        runtime = try makeRuntime()
        return true
    }

    func runsPinned(_ pid: Int32) -> Bool {
        var path = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return false }
        return URL(filePath: String(decoding: path.prefix(Int(length)), as: UTF8.self)).resolvingSymlinksInPath().path == hosting.pinned.executable.resolvingSymlinksInPath().path
    }

    /// 假模型当提供方（Codex 只认配置目录里的），关掉联网的插件、应用、更新与遥测，信任工作目录。
    private static func configureCodex(home: URL, model: FakeModel, work: URL) throws {
        let text = """
            model_provider = "fake"
            model = "gpt-5.5"
            model_reasoning_effort = "low"
            approval_policy = "never"
            sandbox_mode = "workspace-write"
            check_for_update_on_startup = false

            [projects."\(work.path)"]
            trust_level = "trusted"

            [analytics]
            enabled = false

            [features]
            plugins = false
            apps = false
            browser_use = false
            computer_use = false
            remote_plugin = false
            plugin_discovery_prefetch = false

            [model_providers.fake]
            name = "fake"
            base_url = "\(model.baseURL)/v1"
            env_key = "CUEPAD_FAKE_MODEL_KEY"
            wire_api = "responses"

            """
        let daemon = home.appending(path: "app-server-daemon", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: daemon, withIntermediateDirectories: true)
        try text.write(to: home.appending(path: "config.toml"), atomically: true, encoding: .utf8)
        try #"{"autoUpdateEnabled":false}"#.write(to: daemon.appending(path: "settings.json"), atomically: true, encoding: .utf8)
    }

    func stop() async {
        for pid in launched where has("eof.\(pid)") && kill(pid, 0) == 0 { killpg(pid, SIGKILL) }
        if let claude { return await claude.stop() }
        await runtime.stop()()
        bridge.stop()
        model.stop()
        await TestProcesses.stop(under: [root])
        try? FileManager.default.removeItem(at: root)
    }

    func idleOut(_ id: Session.ID) async throws {
        let due = idle.now.addingTimeInterval(Self.idleLimit.seconds)
        try await eventually("歇下、闲置计时起了") { bridge.session(id: id)?.state == .settled && idle.hasSleeper(until: due) }
        idle.advance(Self.idleLimit)
    }

    func open() async throws -> Session.ID {
        try await runtime.open(in: work, launchToken: "t-\(UUID().uuidString)", name: nil, model: modelKey, thinking: nil)
    }

    func hang(_ token: String) {
        model.on({ !$0.tools.isEmpty && $0.prompt.contains(token) }) { _ in .stream(["Working on it"]) }
    }

    func asked(_ token: String) -> Bool { model.requests.contains { !$0.tools.isEmpty && $0.prompt.contains(token) } }

    func converse(_ token: String, in id: Session.ID) async throws -> Session {
        try await bridge.send(SessionMessage(text: token), to: id)
        let session = try #require(bridge.session(id: id))
        try await replied(token, in: session)
        return bridge.session(id: id) ?? session
    }

    func replied(_ token: String, in session: Session) async throws {
        try await eventually("\(token) 的回答落进会话记录") {
            (try? self.record(session))?.messages.contains { $0.role == .known(.pi) && $0.text.contains(token) } == true
        }
    }

    func lastReply(_ session: Session) -> String? {
        (try? record(session))?.messages.last { $0.role == .known(.pi) }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func record(_ session: Session) throws -> HistoryUpdate {
        try History.index(file: try #require(session.sessionFile), agent: session.agent, from: nil, files: scratchFiles)
    }

    func indexed(_ session: Session) -> IndexedSession {
        IndexedSession(id: session.sessionID, path: session.sessionFile?.path ?? "", cwd: work.path, lastActivityAt: .now, agent: session.agent)
    }

    func connect(_ indexed: IndexedSession) async throws -> Session.ID {
        if let live = bridge.session(sessionID: indexed.id) { return live.id }
        return try await runtime.resume(indexed)
    }

    func mark(_ name: String, _ on: Bool) throws {
        let file = wrapper.appending(path: name)
        if on { try Data().write(to: file) } else { try FileManager.default.removeItem(at: file) }
    }

    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: wrapper.appending(path: name).path) }

    var launched: [Int32] { lines("launched").compactMap { Int32($0) } }
    var overlaps: [String] { lines("overlap") }

    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: wrapper.appending(path: name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}
#endif
