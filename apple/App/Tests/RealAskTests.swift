#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 真 Pi 冒烟：同一项目里两条托管的真 Pi 会话（假模型），由他开一轮、问对方。模型在 bash 里跑 App 包里的 `cuepad ask … --wait`：
/// 会话认的是 Pi 给命令带的环境变量与 Pi 进程，问出去的话由这台 Mac 的执行器交给对方，对方答完，发问的那条在同一轮里读到回答。
@Suite(.releasesLibraries, .pinnedPi, .timeLimit(.minutes(4)))
struct RealAskTests {
    /// 同一个项目里两条托管的真 Pi 会话。
    final class Pair {
        let rig: HistoryRulesTests.Rig
        let a: String, b: String
        private let cuepad = "'\(Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path)'"

        init(piExecutable: URL = realPi) async throws {
            rig = try await HistoryRulesTests.Rig(piExecutable: piExecutable)
            let project = try await rig.store.createProject(name: "Work", color: "blue")
            try await rig.store.setDirectory(rig.cwd.path, for: project.id)
            a = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-a", name: nil, model: nil, thinking: nil))).sessionID
            b = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-b", name: nil, model: nil, thinking: nil))).sessionID
            for id in [a, b] {
                try await eventually("\(id) 进了这个项目") { try await rig.store.sessionState(id)?.projectID == project.id }
            }
        }

        /// 他对 `asker` 说 `start`，它那一轮在 bash 里问 `peer`，对方答 `answer`；等发问的那条在同一轮里读到回答、答完。返回它读到的。
        func asks(_ peer: String, _ question: String, answer: String, by asker: String, on start: String) async throws -> [String: Any] {
            let library = "'\(rig.services.location.directory.path)'"
            rig.model.on(start) { [cuepad] request in
                request.step == 0
                    ? .call("bash", ["command": "CUEPAD_LIBRARY_DIR=\(library) \(cuepad) ask \(peer) \(question) --wait 120 --json"])
                    : .say(request.results.last ?? "NO RESULT")
            }
            rig.model.on(question, .say(answer))
            Workspace(services: rig.services).send(start, to: AgentTarget(session: asker))
            try await eventually("\(asker) 这一轮在同一轮里读到 \(peer) 的回答") {
                try await rig.replies(of: asker).last?.contains(answer) == true
            }
            try await eventually("\(asker) 这一轮答完") { try await rig.store.sessionState(asker)?.state == .known(.settled) }
            let result = try #require(rig.model.requests.last { $0.prompt.contains(start) && $0.step == 1 }?.results.last)
            return try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any], "\(result)")
        }
    }

    @Test func 两条托管的Pi会话互问一次_各自在同一轮里读到对方的回答() async throws {
        let pair = try await Pair()
        let rig = pair.rig
        defer { rig.shutdown() }
        let (a, b) = (pair.a, pair.b)
        for (asker, peer, start, question, answer) in [(a, b, "ASK-B", "PEER-QUESTION-1", "PEER-ANSWER-1"), (b, a, "ASK-A", "PEER-QUESTION-2", "PEER-ANSWER-2")] {
            let read = try await pair.asks(peer, question, answer: answer, by: asker, on: start)
            #expect(read["status"] as? String == "answered" && read["reply"] as? String == answer && read["session"] as? String == peer, "\(read)")
            let asked = try #require(rig.model.requests.last { !$0.isTitle && $0.prompt.hasSuffix("\n\(question)") })
            let name = try #require(try await rig.store.sessionNames([asker])[asker])
            #expect(asked.prompt.hasPrefix("［同伴的询问］会话「\(name)」"), "交给对方的话前面说明是哪条会话问的：\(asked.prompt)")
            let said = try await rig.store.chatMessages(of: peer).filter { $0.role == .known(.user) }
            let origins = try await rig.store.deliveryOrigins(among: said.compactMap(\.deliveryID))
            #expect(said.last?.text == question && said.last?.origin(origins)?.asker == asker, "对话里是问的原话，标着谁问的")
        }
    }

    /// 被问过之后，他在 Pi 里自己打一句（不经 CuePad，同终端与 RPC 客户端）开一轮：这一轮是他的，做完照常推、算新回复。
    @Test func 被问过之后他在Pi里自己开的一轮_算他的_做完照常推() async throws {
        let pair = try await Pair(piExecutable: try Self.typablePi())
        let rig = pair.rig
        defer { rig.shutdown() }
        let read = try await pair.asks(pair.b, "PEER-QUESTION-3", answer: "PEER-ANSWER-3", by: pair.a, on: "ASK-B")
        #expect(read["status"] as? String == "answered", "\(read)")
        _ = try await eventually(rig.store, { try $0.sessionState(pair.b) }) { $0?.askedBy == pair.a && $0?.state == .known(.settled) }

        rig.model.on("TYPED-TURN", .say("TYPED-DONE"))
        let pid = try #require(rig.bridge.sessions.first { $0.sessionID == pair.b }?.pid)
        try Self.type(#"{"type":"prompt","message":"TYPED-TURN"}"#, into: pid, agentDirectory: rig.piHome)
        let state = try await eventually(rig.store, { try $0.sessionState(pair.b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "TYPED-DONE" && $0?.answered == true
        }
        #expect(state?.askedBy == nil, "他自己开的一轮记成了同伴问出的")
        #expect(state?.notify != nil, "他自己开的一轮做完了不推")
        #expect(try #require(state).isUnread(try await rig.store.sessionMarks()[pair.b], at: .now), "他自己开的一轮的回复不算新回复")
    }

    /// 包一层的 pi：自己就是那个 Pi 进程（换成真 pi，进程号不变，桥按它认会话），标准输入换成一根管子，
    /// 另起的子进程把 `<agent 目录>/typed/<进程号>` 里新写的行接进去：同在终端或 RPC 客户端里打字，不经 CuePad 的桥扩展。
    static func typablePi() throws -> URL {
        let script = TestLibraries.makeDirectory().appending(path: "pi")
        try """
            #!/usr/bin/python3
            import os, sys, time
            real = '\(realPi.path)'
            read, write = os.pipe()
            home = os.environ.get("PI_CODING_AGENT_DIR")
            if home and os.fork() == 0:
                os.close(read)
                pi = os.getppid()
                typed, seen = os.path.join(home, "typed", str(pi)), 0
                while os.getppid() == pi:
                    try: data = open(typed, "rb").read()
                    except FileNotFoundError: data = b""
                    if len(data) > seen: os.write(write, data[seen:]); seen = len(data)
                    time.sleep(0.05)
                os._exit(0)
            os.close(write)
            if home: os.dup2(read, 0)
            os.execv(real, [real] + sys.argv[1:])

            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    static func type(_ line: String, into pid: Int32, agentDirectory: URL) throws {
        let typed = agentDirectory.appending(path: "typed/\(pid)")
        try FileManager.default.createDirectory(at: typed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((line + "\n").utf8).write(to: typed)
    }
}
#endif
