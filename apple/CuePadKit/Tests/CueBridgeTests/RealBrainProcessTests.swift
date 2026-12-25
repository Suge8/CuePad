#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

@MainActor
@Suite(RealAgents.tiered, .serialized, .timeLimit(.minutes(5)))
struct RealBrainProcessTests {
    @Test(.tags(.smoke), arguments: RealAgents.kinds) func stoppingLeavesNoProcessesOrHistory(_ runtime: AgentKind) async throws {
        try RealAgents.require(runtime)
        let rig = try await RealBrainTests.Rig(runtime)
        try await rig.brain.send("Reply with the single word OK.")
        try await rig.finished()

        let tree = try processTree(containing: rig.marker)
        #expect(tree.count >= 2)
        let sandbox = rig.sandbox
        if let sandbox {
            try await sandbox.run(["service", "start"])
            #expect(try await openCodeSessions(in: rig.directory, sandbox).count == 1)
        }
        await rig.brain.stop()()
        try await eventually("报告退出") { rig.events.last == .exited(nil) }
        let survivors = tree.filter { kill($0, 0) == 0 }
        #expect(survivors == [], "没退出的进程：\(survivors)")

        switch runtime {
        case .pi:
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: rig.sessions.path)) ?? []) == [])
        case .codex:
            #expect(codexSessions(mentioning: rig.marker, in: rig.directory.deletingLastPathComponent().appending(path: "codex/sessions")) == [])
        case .claudeCode:
            #expect(claudeTranscripts(for: rig.marker, in: rig.directory.deletingLastPathComponent().appending(path: "config/projects")) == [])
        case .opencode:
            let sandbox = try #require(sandbox)
            let left = try await openCodeSessions(in: rig.directory, sandbox)
            try await sandbox.stop()
            #expect(left.isEmpty, "\(left)")
        case .grok:
            let sessions = rig.directory.deletingLastPathComponent().appending(path: "grok-user/sessions")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: sessions.path)) ?? []).filter { $0.contains(rig.marker) } == [])
        case .dsh:
            let dshHome = rig.directory.deletingLastPathComponent().appending(path: "dsh")
            #expect(!FileManager.default.fileExists(atPath: dshHome.appending(path: DshRuntime.sessions).path))
        case .agy:
            preconditionFailure("Antigravity 不在 RealAgents.kinds 里")
        }
    }

    /// 大脑进程刚死、值班还没处理这次退出时他换了模型（杀掉紧接着换；进程没了再等 2 秒，大脑对象已看到退出）：这家不能报成"不认这个模型"，
    /// 否则值班把他选的模型改回去；值班按大脑出了问题重起，重起的大脑用他选的模型。
    @Test(arguments: RealAgents.kinds, [true, false]) func switchingModelJustAfterTheBrainDiedIsNotARejection(_ runtime: AgentKind, immediately: Bool) async throws {
        try RealAgents.require(runtime)
        let other = try #require(otherBrainModel(runtime))
        let rig = try await RealBrainTests.Rig(runtime)
        try await rig.brain.send("Reply with the single word OK.")
        try await rig.finished()

        let tree = try processTree(containing: rig.marker)
        for pid in tree { kill(pid, SIGKILL) }
        if !immediately {
            try await eventually("大脑的进程都没了") { tree.allSatisfy { kill($0, 0) != 0 } }
            try await Task.sleep(for: .seconds(2))
        }
        var thrown: (any Error)?
        do { try await rig.brain.configure(model: other, effort: nil) } catch { thrown = error }
        await rig.brain.stop()()
        try await rig.sandbox?.stop()
        if case .rejected = thrown as? HostedSessionError { Issue.record("大脑死后换模型报成了不认这个模型：\(String(reflecting: thrown))") }

        let restarted = try await RealBrainTests.Rig(runtime, model: other)
        try await restarted.brain.send("Reply with the single word OK.")
        try await restarted.finished()
        await restarted.brain.stop()()
        try await restarted.sandbox?.stop()
        let used = try #require(restarted.request("Reply with the single word OK.")?.model)
        #expect(used.contains(try #require(other.split(separator: "/").last)), "重起的大脑请求的是 \(used)")
    }

    /// 一轮中途大脑被杀（不是报错）：只报退出，不报这一轮出错或收尾——值班按大脑出了问题退回这一轮收下的话重交（`CueKeeper.broke`），
    /// 不会当成出错的一轮就此答复（那只在收到收尾时）。
    @Test(arguments: RealAgents.kinds) func killedMidTurnReportsOnlyTheExit(_ runtime: AgentKind) async throws {
        try RealAgents.require(runtime)
        let rig = try await RealBrainTests.Rig(runtime)
        let gate = FakeGate()
        rig.model?.on("Think slowly") { _ in .held(gate, then: .say("late")) }
        try await rig.brain.send("Think slowly.")
        try await eventually("请求挂在模型那里") { gate.held > 0 }

        for pid in try processTree(containing: rig.marker) { kill(pid, SIGKILL) }
        try await eventually("报告退出") { rig.events.contains { if case .exited = $0 { true } else { false } } }
        await rig.brain.stop()()
        try await rig.sandbox?.stop()
        let turn = rig.events.drop { $0 != .turnStarted }
        #expect(!turn.contains(.turnFinished) && !turn.contains { if case .failed = $0 { true } else { false } }, "\(rig.events)")
    }

    private func openCodeSessions(in directory: URL, _ sandbox: OpenCodeSandbox) async throws -> [Any] {
        try await sandbox.api("GET", "/api/session?directory=" + OpenCodeClient.escaped(directory.path))["data"] as? [Any] ?? []
    }

    private func processTree(containing marker: String) throws -> [pid_t] {
        let ps = Process()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid=,command="]
        let out = Pipe()
        ps.standardOutput = out
        let exit = try ProcessExit(launching: ps)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        _ = exit.blockingValue
        let rows = text.split(separator: "\n").compactMap { line -> (pid: pid_t, ppid: pid_t, command: String)? in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = pid_t(parts[0]), let ppid = pid_t(parts[1]) else { return nil }
            return (pid, ppid, String(parts[2]))
        }
        let parent = Dictionary(rows.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { a, _ in a })
        var root = try #require(rows.first { $0.command.contains(marker) }).pid
        while let up = parent[root], up != getpid(), up > 1 { root = up }
        var tree = [root]
        var index = 0
        while index < tree.count {
            tree += rows.filter { $0.ppid == tree[index] }.map(\.pid)
            index += 1
        }
        return tree
    }

    private func codexSessions(mentioning marker: String, in root: URL) -> [String] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.pathExtension == "jsonl" && ((try? String(contentsOf: $0, encoding: .utf8))?.contains(marker) ?? false) }.map(\.path)
    }

    private func claudeTranscripts(for marker: String, in root: URL) -> [String] {
        let projects = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.contains(marker) }
        return projects.flatMap { project in
            ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: project).path)) ?? []).filter { $0.hasSuffix(".jsonl") }
        }
    }
}
#endif
