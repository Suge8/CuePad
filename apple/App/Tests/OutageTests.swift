#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Synchronization
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct OutageTests {
    /// 12-31 16:26 的故障：中转把登录失效包成 502，三条会话一起停下。
    @Test func 登录过期停下几条_只提示一次_只算一件等你_登录好了都接着做_没登好前不往对话里说话() async throws {
        var loggedIn = false, asked = 0
        let app = TestApp(cue: CueDependencies(
            launch: { _, _ in CuePad.CueLaunch(executable: URL(filePath: "/usr/bin/true"), path: "", agents: []) }, helper: URL(filePath: "/usr/bin/true"),
            notifier: RecordingCueNotifier(), ask: { _, _ in
                asked += 1
                guard loggedIn else { throw HostedSessionError.rejected(Self.expired) }
                return "OK"
            }))
        let services = app.services!, store = services.store
        services.start()
        let stops = services.sessionFeed.stops()
        var told: [String] = []
        let listening = Task { for await stop in stops { told += stop.alerts.map(\.content.title) } }
        defer { listening.cancel() }

        var sessions: [FakeExtension] = []
        for id in ["a", "b", "c"] {
            let session = try await app.host.connect(id, cwd: app.directory.path)
            sessions.append(session)
            session.setState(["kind": "thinking"])
            try await eventually("\(id) 开工") { try await store.sessionState(id)?.state.isWorking == true }
        }
        for session in sessions { session.setState(["kind": "error", "error": Self.expired]) }

        try await eventually("三条停在同一处") { try await store.outages().map(\.sessions.count) == [3] }
        try await eventually("只算一件等你") { services.sessionFeed.rail.waitingCount == 1 }
        #expect(services.sessionFeed.rail.outages.map(\.fault.request) == ["重新登录 Test"])
        try await eventually("提示了") { !told.isEmpty }

        try await eventually("问了一句，还没登好") {
            services.recovery.hurry { $0 == .login }
            return asked > 0
        }
        await quietPeriod(.milliseconds(300))
        #expect(sessions.allSatisfy { !$0.received.contains("retry") })
        #expect(told == ["重新登录 Test"])

        loggedIn = true
        try await eventually("三条都接着做") {
            services.recovery.hurry { $0 == .login }
            return sessions.allSatisfy { $0.received.contains("retry") }
        }
        #expect(sessions.allSatisfy { $0.received.count { $0 == "retry" } == 1 })
    }

    /// 问得通、真的接着做又断：每接一回就在对话里多一句、多花一次钱，几回之后停下来等他。
    @Test func 问得通却一接着做就又断_接几回就停手_等他看一眼() async throws {
        let app = TestApp(cue: CueDependencies(
            launch: { _, _ in CuePad.CueLaunch(executable: URL(filePath: "/usr/bin/true"), path: "", agents: []) }, helper: URL(filePath: "/usr/bin/true"),
            notifier: RecordingCueNotifier(), ask: { _, _ in "OK" }))
        let services = app.services!, store = services.store
        services.start()
        let session = try await app.host.connect("a", cwd: app.directory.path)
        let ack = session.onCommand
        session.onCommand = { [weak session] connection, command in
            if command["t"] as? String == "retry" {
                session?.setState(["kind": "thinking"])
                session?.setState(["kind": "error", "error": "Overloaded"])
            }
            return ack(connection, command)
        }
        session.setState(["kind": "thinking"])
        try await eventually("开工") { try await store.sessionState("a")?.state.isWorking == true }
        session.setState(["kind": "error", "error": "Overloaded"])

        try await eventually("停下来等他") {
            services.recovery.hurry { $0 == .busy }
            return try await store.outages().first?.needsYou == true
        }
        let tried = session.received.count { $0 == "retry" }
        for _ in 0..<20 {
            services.recovery.hurry { $0 == .busy }
            await quietPeriod(.milliseconds(50))
        }
        #expect(tried <= 3 && session.received.count { $0 == "retry" } == tried)
    }

    @Test func 额度说好几点恢复先不找他_到了时候还没恢复就找他() async throws {
        let app = TestApp(), store = app.services.store, source = Fault.Source(agent: .codex, provider: "codex")
        try await app.runtimeRecorder(on: TestApp.hostID).update(
            sessionID: "a", state: .error, detail: "usage limit", fault: Fault(.quota, at: source, until: .now.addingTimeInterval(3600)), title: "a", agent: .codex)
        let outage = try #require(try await store.outages().first)
        #expect(!outage.needsYou)

        try await store.refault(outage, to: Fault(.quota, at: source), saying: "usage limit")

        #expect(try await store.outages().map(\.needsYou) == [true])
    }

    /// 没有「重跑」接口的几家：接着做是对它说一句「继续」，还在原来那条对话里。
    @Test func 真的ClaudeCode登录过期停下_登录好了在原来那条里接着做() async throws {
        let loggedIn = Atomic(false)
        let cue = CueDependencies(
            launch: { _, _ in CuePad.CueLaunch(executable: URL(filePath: "/usr/bin/true"), path: "", agents: []) }, helper: URL(filePath: "/usr/bin/true"),
            notifier: RecordingCueNotifier(), ask: { _, _ in
                guard loggedIn.load(ordering: .relaxed) else { throw HostedSessionError.rejected("401 OAuth token has expired") }
                return "OK"
            })
        try await ClaudeRig.run(wrapper: "export CLAUDE_CODE_MAX_RETRIES=0; exec \"$REAL\" \"$@\"", cue: cue) { rig in
            rig.model.on({ _ in !loggedIn.load(ordering: .relaxed) }) { _ in .fail("OAuth token has expired. Please obtain a new token or refresh your existing token.", status: 401) }
            let id = try await rig.runtime.open(in: rig.work, launchToken: "outage", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(rig.bridge.session(id: id)).sessionID
            Workspace(services: rig.services).send("读一遍", to: AgentTarget(session: sessionID))
            try await eventually("停在登录上") { try await rig.store.outages().first?.id.kind == .login }
            #expect(try await rig.store.outages().map(\.fault.request) == ["重新登录 Claude"])

            loggedIn.store(true, ordering: .relaxed)
            try await eventually("接着做完") {
                rig.services.recovery.hurry { $0 == .login }
                return try await rig.replies(of: sessionID).last?.hasSuffix("读一遍\n\n继续") == true
            }
            try await eventually("那一处好了") { try await rig.store.outages().isEmpty }
            #expect(try await !rig.store.chatMessages(of: sessionID).contains { $0.text.contains("401") }, "报错只写在卡上，不当成它答的话")
        }
    }

    private static let expired = #"502: {"code":null,"message":"Claude Code: Claude Code could not authenticate this account; sign in again in magpie","param":null,"type":"api_error"}"#
}
#endif
