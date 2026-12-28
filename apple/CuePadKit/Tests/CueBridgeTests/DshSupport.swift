#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

func commandLine(of pid: Int32) -> String {
    let ps = Process()
    ps.executableURL = URL(filePath: "/bin/ps")
    ps.arguments = ["-p", String(pid), "-o", "command="]
    let output = Pipe()
    ps.standardOutput = output
    guard let exit = try? ProcessExit(launching: ps) else { return "" }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    _ = exit.blockingValue
    return text
}

@MainActor
final class DshRig {
    let root: URL
    let bridge: Bridge
    let fake: FakeModel
    let paths: AgentPaths
    let runtime: DshRuntime
    let model = ModelKey(provider: "deepseek-official", id: "deepseek-flash")
    var work: URL { root.appending(path: "work", directoryHint: .isDirectory) }

    /// 登录同真人：钥匙存在它的目录里，不经环境给
    static func environment(_ fake: FakeModel, in root: URL) throws -> [String: String] {
        let dsh = root.appending(path: "dsh")
        for directory in [root.appending(path: "home"), dsh] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let login = dsh.appending(path: ".credentials.yaml")
        try Data("version: 1\nrefs:\n  DEEPSEEK_API_KEY: fake-key\n".utf8).write(to: login)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: login.path)
        return PinnedAgent.dsh.environment(home: root.appending(path: "home"), [
            "DSH_HOME": dsh.path, "DEEPSEEK_BASE_URL": fake.baseURL, "DEEPSEEK_SEARCH_BASE_URL": fake.baseURL, "DSH_TELEMETRY_DISABLED": "1",
        ])
    }

    init(fake: FakeModel? = nil) async throws {
        try PinnedAgent.dsh.require()
        root = try makeTempDirectory().resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appending(path: "work"), withIntermediateDirectories: true)
        let model: FakeModel
        if let fake { model = fake } else { model = try await FakeModel() }
        self.fake = model
        paths = AgentPaths(environment: try Self.environment(model, in: root))
        bridge = Bridge(socketDirectory: root.appending(path: "s", directoryHint: .isDirectory))
        runtime = DshRuntime(bridge: bridge, paths: paths, brief: SessionBrief(cuepad: PiProcess.cuepad), dsh: { PinnedAgent.dsh.executable }, locate: { PinnedAgent.dsh.locator }, timing: noDeadline)
        try bridge.start()
    }

    func stop() async {
        await runtime.stop()()
        bridge.stop()
        fake.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// 它与子代理向模型要回答的请求：dsh 探连接的 `GET /`、起会话名的不算
    var asks: [FakeRequest] { fake.requests.filter { $0.api == .messages && !$0.isTitle } }

    /// 它叫模型压缩上下文的请求：各版本的说法不一样
    nonisolated static func compacts(_ request: FakeRequest) -> Bool {
        ["CHECKPOINT COMPACTION", "acting as a compaction engine"].contains(where: request.prompt.contains)
    }

    func onCompaction(_ reply: FakeReply) { fake.on(Self.compacts) { _ in reply } }

    /// 开好会话，斜杠命令的清单也到了
    func open(_ token: String) async throws -> Session.ID {
        try await listed(try await runtime.open(in: work, launchToken: token, name: nil, model: model, thinking: nil))
    }

    /// 等它的进程退了，再打开这个会话
    func reopen(_ session: Session) async throws -> Session.ID {
        try await eventually("进程退了") { bridge.session(sessionID: session.sessionID) == nil }
        let file = try #require(session.sessionFile).path
        return try await listed(try await runtime.resume(IndexedSession(id: session.sessionID, path: file, cwd: work.path, lastActivityAt: .now, agent: .dsh)))
    }

    private func listed(_ id: Session.ID) async throws -> Session.ID {
        try await eventually("斜杠命令的清单到了") { bridge.session(id: id)?.commands.isEmpty == false }
        return id
    }

    /// 叫它跑一条命令：停下时要收拾到 `release(name)` 才退。跑起来、开始收拾、收拾完各留一个文件（`has`）
    func slow(_ name: String) -> FakeReply {
        let tidying = "touch \(name)-ending; until [ -e \(name)-released ]; do sleep 0.02; done; touch \(name)-ended; exit"
        return .call("bash", ["command": "trap '\(tidying)' TERM; touch \(name)-began; sleep 30 & wait", "description": name])
    }

    func release(_ name: String) throws { try Data().write(to: work.appending(path: "\(name)-released")) }

    /// 他自己装了个插件，每一步之前都要等：`release("step")` 才放行，`step-fails` 出现就出错，`step-vetoed` 出现就不许它看（`step-returned` 也在就放回收件箱）。
    /// 上下文快满时先压缩也是这样等着：话收下了，它还没读到
    func holdsEveryStep() throws {
        let plugin = root.appending(path: "hold.mjs"), home = root.appending(path: "dsh")
        try Data("""
            import { existsSync } from "node:fs";
            export const name = "hold";
            export function apply(ctx) {
              ctx.on("agent/pre-step", async ({ agent, messages, signal }, next) => {
                while (!existsSync("step-released")) {
                  if (existsSync("step-fails")) throw new Error("no luck today");
                  if (existsSync("step-vetoed")) {
                    if (existsSync("step-returned")) agent.inbox.splice("next-step", 0, 0, messages);
                    return { kind: "reject" };
                  }
                  await new Promise((done) => setTimeout(done, 10));
                  signal.throwIfAborted();
                }
                return next();
              });
            }

            """.utf8).write(to: plugin)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("- insert: [{ id: hold, name: '\(plugin.path)' }]\n".utf8).write(to: home.appending(path: "cordis.patch.yml"))
    }

    /// 插进在跑的这一轮。假模型收到请求可能早于 CuePad 读到“在跑”，等读到了再插
    func remind(_ note: String, in id: Session.ID) async throws {
        try await eventually("显示在工作") { bridge.session(id: id)?.state.isWorking == true }
        try await bridge.remind(note, in: id)
    }

    func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: work.appending(path: file).path) }

    /// 会话记录里已经有这些话，还没被它读到的（收件箱里的）也算
    func recorded(_ id: Session.ID, _ words: [String]) throws -> Bool {
        let text = try String(contentsOf: try #require(bridge.session(id: id)?.sessionFile), encoding: .utf8)
        return words.allSatisfy(text.contains)
    }

    /// 同上，在它或子代理的记录里（各有一份）
    func recorded(anywhere words: String) throws -> Bool {
        let sessions = try #require(FileManager.default.enumerator(at: root.appending(path: "dsh"), includingPropertiesForKeys: nil))
        return try sessions.contains { file in
            guard let file = file as? URL, file.lastPathComponent == DshHistory.fileName else { return false }
            return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").contains { $0.contains("agent/inbox/spliced") && $0.contains(words) }
        }
    }

    func say(_ line: String, to id: Session.ID) async throws {
        if line.hasPrefix("/") { try await bridge.command(line, in: id) } else { try await bridge.send(SessionMessage(text: line), to: id) }
    }

    func messages(_ session: Session) throws -> [ChatMessage] {
        try History.index(file: try #require(session.sessionFile), agent: .dsh, from: nil, files: scratchFiles).messages
    }

    func replies(_ session: Session) -> [String] {
        ((try? messages(session)) ?? []).filter { $0.role == .known(.pi) }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func settled(_ id: Session.ID, replying text: String) async throws {
        try await eventually("这一轮做完，回答里有 \(text)") {
            self.bridge.session(id: id).map { $0.state == .settled && self.replies($0).last?.contains(text) == true } == true
        }
    }
}

@MainActor
func withDshRig(_ body: (DshRig) async throws -> Void) async throws {
    let rig = try await DshRig()
    do { try await body(rig) } catch { await rig.stop(); throw error }
    await rig.stop()
}
#endif
