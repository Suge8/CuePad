#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 复核 feat/ask：越权、并发、副作用与读回。用 AskTests 的那套（真命令行、假扩展、每条会话一个 Agent 进程）。
extension AskTests {
    /// `--reply` 不认是谁在读：别的会话（或任何带着某个会话变量的进程）拿请求号、甚至 4 位前缀，就读到别人问到的回答。
    @Test func 审_别的会话拿请求号读不到不是自己问的回答() async throws {
        let sessions = try await hosted("asker", "target", "third")
        try await userTalks("问问它", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "密钥放哪了？", "--json", in: "asker").json()["id"] as? String)
        try await eventually("对方收到") { sessions["target"]?.messages.count == 1 }
        try answers("在 ~/.secrets/prod.env", in: "target")

        let byThird = try await agentRuns("ask", "--reply", String(id.prefix(4)), "--wait", "30", "--json", in: "third").result()
        #expect(byThird.code != 0, "third 没问过，却读到了：\(byThird.out)")
        let byNobody = try await agentRuns("ask", "--reply", id, "--json", in: "no-such-session").result()
        #expect(byNobody.code != 0, "不在任何会话里的进程也读到了：\(byNobody.out)")
    }

    /// 两条会话记着同一个 Agent 进程（OpenCode 的所有会话都记着同一个服务进程：OpenCodeRuntime 只有一个 connection，
    /// 会话的 pid 都是 connection.pid）：进程认不出是哪一条在问，任何一条都能以另一条的名义问、用掉它这一轮的那一次。
    @Test func 审_两条会话记着同一个进程时_一条不能冒用另一条的名义问() async throws {
        let sessions = try await hosted("real-asker", "target")
        try await connect("impostor", processOf: "real-asker")
        try await userTalks("问问 target", to: "real-asker")
        // 命令实际是 impostor 的 Agent 跑的（同一个进程），把会话变量改成 real-asker
        let forged = try await agentRuns("ask", "target", "以别人名义的话", in: "real-asker", from: "impostor").result()
        #expect(forged.code != 0 && forged.err.contains("share one process"), "进程认不出是谁，以 real-asker 的名义问出去了：\(forged)")
        if forged.code == 0 { try await eventually("target 收到冒名的话") { sessions["target"]?.messages.count == 1 } }
    }

    /// 同一轮里同时起两个 cuepad ask（问两条不同的会话）：BEGIN IMMEDIATE 下只成一条
    @Test func 审_同一轮并发起两个ask_只成一条() async throws {
        let sessions = try await hosted("asker", "one", "two")
        try await userTalks("两边都问问", to: "asker")
        let first = try agentRuns("ask", "one", "你那边？", in: "asker")
        let second = try agentRuns("ask", "two", "你那边？", in: "asker")
        let (a, b) = (try await first.result(), try await second.result())
        #expect([a.code, b.code].sorted() == [0, 1], "\(a) \(b)")
        try await Task.sleep(for: .seconds(1))
        #expect((sessions["one"]?.messages.count ?? 0) + (sessions["two"]?.messages.count ?? 0) <= 1)
    }

    /// 走查（12-25）：歇着的会话进程会自己退，问它时回"已经结束，或不在这台 Mac 上"。
    @Test func 对方歇着_进程已退_叫起来答() async throws {
        let folder = rig.directory.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await services.store.createProject(name: "Work", color: "blue")
        try await services.store.setDirectory(folder.path, for: project.id)
        services.start()
        for id in ["asker", "target"] {
            _ = try await rig.host.connect(id, cwd: folder.path, pid: try shells.shell(of: id).pid)
            try await eventually("\(id) 进了这个项目") { try await services.store.sessionState(id)?.projectID == project.id }
        }
        let target = try #require(rig.host.extensions["target"])
        try await userTalks("先说一句", to: "target")
        try answers("说了", in: "target")
        try await eventually("歇下、文件读过") {
            guard try await services.store.sessionState("target")?.answered == true else { return false }
            return try await services.store.indexedSession("target") != nil
        }
        try await userTalks("问问它", to: "asker")
        target.close(bye: "quit")
        try await eventually("进程退了") { services.bridge.session(sessionID: "target") == nil }
        let result = try await agentRuns("ask", "target", "在吗？", "--json", in: "asker").json()
        let id = try #require((result["id"] as? String).flatMap(UUID.init(uuidString:)))
        let done = try await eventually(services.store, { try $0.deliveryRequest(id) }) { $0?.isOpen == false }
        #expect(done?.status == .known(.succeeded), "\(String(describing: done?.failure))")
        #expect(rig.host.extensions["target"]?.messages.last?.text.hasSuffix("在吗？") == true)
    }

    /// 出错停下的会话有东西等他看（`needsYou`），不是空闲：同伴的一轮开在它上面，出错就被盖掉
    @Test func 审_对方出错停下时不问() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        try await userTalks("跑个构建", to: "target")
        target.setState(["kind": "error", "error": "构建挂了：磁盘满"])
        try await eventually("对方出错停下") { try await services.store.sessionState("target")?.state == .known(.error) }
        try await userTalks("问问 target", to: "asker")
        let asking = try await agentRuns("ask", "target", "你那边怎么样？", in: "asker").result()
        #expect(asking.code != 0, "出错停下的会话照样被问：\(asking)")
        if asking.code == 0 {
            try await eventually("对方收到") { target.messages.count == 2 }
            try answers("还行", in: "target")
            let after = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.answered == true }
            #expect(after?.state == .known(.error), "问完之后出错不见了：\(String(describing: after?.state))")
        }
    }

    /// 被问的那一轮一句话没说就停下（只跑了工具、或模型空回）：--wait 应当拿到"停下了"，而不是等满再报"还在做"。
    /// 真 Pi 这样的一轮也以一条空的助手消息收尾，读进来才算收尾；之前读到的是"停下了，回答还没读进来"
    @Test func 审_对方这一轮没说话就停下_wait拿到停下() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("问问它", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "在吗？", "--json", in: "asker").json()["id"] as? String)
        let target = try #require(sessions["target"])
        try await eventually("对方收到") { target.messages.count == 1 }
        target.setState(["kind": "thinking"])
        try await eventually("对方开工") { try await services.store.sessionState("target")?.state.isWorking == true }
        target.setState(["kind": "idle"])
        try await eventually("对方停下") { try await services.store.sessionState("target")?.state == .known(.settled) }
        let pending = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(pending["status"] as? String == "answerPending", "停下了、收尾那条还没读进来：\(pending)")
        try #require(rig.host.sessionFiles["target"]).reply("")
        let started = ContinuousClock.now
        let answer = try await agentRuns("ask", "--reply", id, "--wait", "8", "--json", in: "asker").json()
        let waited = ContinuousClock.now - started
        #expect(answer["status"] as? String == "noAnswer", "收尾是一条空的助手消息（真 Pi 的空回答），等了 \(waited)：\(answer)")
    }

    /// Cue 不值班：同伴问出的一轮歇下照样给他推"做完了"（notify），他没开这一轮
    @Test func 审_Cue不值班时_同伴问出的一轮歇下不给他推做完了() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("问问它", to: "asker")
        _ = try await agentRuns("ask", "target", "好了吗？", "--json", in: "asker").json()
        try await eventually("对方收到") { sessions["target"]?.messages.count == 1 }
        try answers("好了", in: "target")
        let state = try #require(try await eventually(services.store, { try $0.sessionState("target") }) { $0?.answered == true && $0?.askedBy == "asker" })
        #expect(state.notify == nil, "同伴问出的一轮歇下推给了他：\(String(describing: state.notify))")
    }
}
#endif
