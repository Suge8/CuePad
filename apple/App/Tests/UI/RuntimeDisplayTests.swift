import CueStore
import Foundation
import Testing
@testable import CuePad
#if os(macOS)
import CueBridge
#endif

@Suite(.releasesLibraries)
struct RuntimeDisplayTests {
    @Test func 离线与系统重启不沿用旧报告_同boot重开仍保留确认_回填不续命() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let store = app.services.store
        let workspace = Workspace(services: app.services)
        let recorder = try await app.runtimeRecorder(on: "mac-a", boot: "test-boot")
        var tasks: [UUID] = []
        for (id, state) in [("working", WorkState.thinking), ("compacting", .compacting), ("delegating", .delegating)] {
            let task = try await workspace.createTask(id, in: Project.defaultID)
            tasks.append(task.id)
            try await recorder.update(sessionID: id, state: state, title: id, hosted: true, subagents: [
                SubagentState(name: "builder", role: "工程师", phase: .known(.running)),
                SubagentState(name: "builder", role: "审查员", phase: .known(.review)),
            ])
            try await store.bindSession(id, to: task.id)
            try await store.writeTranscript(SessionTranscript(sessionID: id, messages: [
                ChatMessage(sessionID: id, entryID: "u1", seq: 1, role: .user, text: "关机前的工作", at: clock.now),
            ], recap: Recap(lastPrompt: "关机前的工作")))
        }
        func now() async throws -> CueNow {
            CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        }
        let snapshot = try await now()
        #expect(snapshot.agentCount == 9)
        #expect(snapshot.subagents == 3 && snapshot.tally.moving == 3 && snapshot.hasConfirmedActivity)
        _ = app.relaunch()
        try await store.recordMacPresence(host: "mac-a", bootID: "test-boot") { true }
        #expect(try await now().tally.moving == 3)

        try await store.recordMacPresence(host: "mac-a", bootID: "test-boot") { false }
        let offline = try await now()
        #expect(offline.agentCount == 0)
        #expect(offline.subagents == 0 && offline.tally.moving == 0 && offline.advancing == 3)
        #expect(offline.isLive && !offline.hasConfirmedActivity)
        #expect(offline.items.count == 3 && offline.items.allSatisfy { $0.kind == .unconfirmed }, "\(offline.items.map(\.kind))")
        #expect(snapshot.shown(at: snapshot.at + 601).items.allSatisfy { $0.kind == .unconfirmed }, "\(snapshot.shown(at: snapshot.at + 601).items.map(\.kind))")
        let board = try await TaskBoard.read(from: store)
        #expect(board.advancing.allSatisfy { workspace.shown($0.agent!).status == .offline(mac: MacAgents.unnamed) })
        #expect(snapshot.shown(at: snapshot.at + 601).tally.moving == 0)
        #expect(snapshot.shown(at: snapshot.at + 601).isLive && !snapshot.shown(at: snapshot.at + 601).hasConfirmedActivity)

        try await store.recordMacPresence(host: "mac-a", bootID: "new-system-boot") { true }
        try await store.writeTranscript(SessionTranscript(sessionID: "compacting", messages: [], recap: Recap(lastReply: "晚到的历史")))
        let after = try #require(try await store.sessionItems(sessionIDs: ["compacting"])["compacting"]?.state)
        #expect(after.state == .known(.compacting) && after.bootID == "test-boot")
        #expect(try await !store.runtimeIsConfirmed(after, at: clock.now))
        #expect(try await now().tally.moving == 0)
        for id in tasks { #expect(try await store.card(id)?.status == .inProgress) }
        let reports = try await store.sessionItems(sessionIDs: ["working", "compacting", "delegating"])
        #expect(reports["working"]?.state.state == .known(.thinking))
        #expect(reports["delegating"]?.state.state == .known(.delegating))
        for id in ["working", "compacting", "delegating"] {
            #expect(try await store.chatMessages(of: id).map(\.text) == ["关机前的工作"])
        }
    }

    @Test func 多台Mac按各自期限失效_同件并行去重_到期由订阅重读() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let workspace = Workspace(services: app.services), store = app.services.store
        let task = try await workspace.createTask("两台 Mac 并行交付", in: Project.defaultID)
        let first = try await store.createTask("实现", under: task.id)
        let second = try await store.createTask("审查", under: task.id)
        let a = try await app.runtimeRecorder(on: "mac-a", boot: "test-boot")
        try await a.update(sessionID: "a", state: .thinking, title: "实现", subagents: [
            SubagentState(name: "builder", role: "工程师", phase: .known(.running)),
        ])
        try await store.bindSession("a", to: first.id)
        clock.advance(.seconds(240))
        let b = try await app.runtimeRecorder(on: "mac-b", boot: "test-boot")
        try await b.update(sessionID: "b", state: .delegating, title: "审查", subagents: [
            SubagentState(name: "reviewer", role: "审查员", phase: .known(.running)),
        ])
        try await store.bindSession("b", to: second.id)
        func now() async throws -> CueNow {
            CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        }
        let snapshot = try await now()
        #expect(snapshot.agentCount == 4)
        #expect(snapshot.advancing == 1 && snapshot.tally.moving == 1 && snapshot.subagents == 2)
        let aExpires = snapshot.at + 360
        let onlyB = snapshot.shown(at: aExpires)
        #expect(onlyB.agentCount == 2)
        #expect(onlyB.tally.moving == 1 && onlyB.tally.delegating == 1 && onlyB.subagents == 1)
        #expect(onlyB.items.first?.kind == .delegating)
        let expired = snapshot.shown(at: snapshot.at + 600)
        #expect(expired.agentCount == 0)
        #expect(expired.tally.moving == 0 && expired.subagents == 0 && expired.advancing == 1 && expired.isLive)
        #expect(snapshot.nextShownChange(after: snapshot.at) == aExpires)

        clock.advance(.seconds(360))
        let fresh = try await now()
        #expect(fresh.tally == onlyB.tally && fresh.subagents == onlyB.subagents)
        var expiration = store.observe { try CueReading.Read.read(from: $0, widget: false) }.makeAsyncIterator()
        _ = try #require(try await expiration.next())
        try await clock.waitForSleeper()
        clock.advance(.seconds(601))
        let reread = try #require(try await expiration.next())
        let timedOut = CueNow(reread.digest, at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        #expect(timedOut.tally.moving == 0 && timedOut.subagents == 0 && timedOut.unconfirmed && timedOut.isLive)
    }

    @Test func 八台Mac八件在跑_活动推送的完整信封不超过4096字节() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let workspace = Workspace(services: app.services), store = app.services.store
        let task = try await workspace.createTask("两台 Mac 并行交付", in: Project.defaultID)
        let b = try await app.runtimeRecorder(on: "mac-b", boot: "test-boot")
        try await b.update(sessionID: "b", state: .delegating, title: "审查", subagents: [
            SubagentState(name: "reviewer", role: "审查员", phase: .known(.running)),
        ])
        try await store.bindSession("b", to: task.id)
        for index in 0..<7 {
            clock.advance(.seconds(1))
            let task = try await workspace.createTask("并行交付含中文任务名称与归属第\(index)项", in: Project.defaultID)
            let recorder = try await app.runtimeRecorder(on: "extra-\(index)")
            try await recorder.update(sessionID: "extra-\(index)", state: .thinking, title: task.title)
            try await store.bindSession("extra-\(index)", to: task.id)
        }
        try await app.runtimeRecorder(on: "mac-ask").update(
            sessionID: "ask", state: .waitingForUser, title: "并行交付需要确认",
            question: Question(promptID: "p", kind: .confirm, text: "提交前需要确认全部并行修改已经验收并通过检查，推送全部并行交付的修复吗？"))
        try await store.bindSession("ask", to: store.createTask("并行交付需要确认").id)
        _ = try await store.updateCueProfile { profile in
            profile.hostID = "mac-b"
            profile.enabledAt = clock.now
        }
        try await b.updateCue(.tool, detail: "read · Sources/Runtime/SharedRuntimeProjection.swift")
        let full = CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        let content = try ActivityPush.fitted(CueActivityState(now: full))
        let bytes = try JSONEncoder().encode(ActivityPush.Payload(content)).count
        #expect(full.items.count == 8 && full.isBusy && full.first?.detail != nil && bytes <= 4096)
    }


    @Test func 同件事的等你回答到期不遮住另一台仍在跑的会话_后续快照与即时读取相同() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing), workspace = Workspace(services: app.services), store = app.services.store
        let task = try await workspace.createTask("并行推进", in: Project.defaultID)
        let askLeaf = try await store.createTask("发布", under: task.id)
        let runningLeaf = try await store.createTask("测试", under: task.id)
        let a = try await app.runtimeRecorder(on: "mac-a", boot: "test-boot")
        try await a.update(sessionID: "asking", state: .waitingForUser, title: "发布", question: Question(promptID: "p", kind: .confirm, text: "推送吗？"))
        try await store.bindSession("asking", to: askLeaf.id)
        clock.advance(.seconds(240))
        let b = try await app.runtimeRecorder(on: "mac-b", boot: "test-boot")
        try await b.update(sessionID: "running", state: .thinking, title: "测试")
        try await store.bindSession("running", to: runningLeaf.id)
        func now() async throws -> CueNow {
            CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        }
        let snapshot = try await now()
        #expect(snapshot.tally.asks == 1 && snapshot.advancing == 0)
        let afterA = snapshot.shown(at: clock.now + 360)
        #expect(afterA.tally.asks == 0 && afterA.advancing == 1 && afterA.tally.moving == 1)
        #expect(afterA.items.count == 1 && afterA.items.first?.kind == .running && afterA.items.first?.name == "并行推进")
        clock.advance(.seconds(360))
        let fresh = try await now()
        #expect(fresh.tally == afterA.tally && fresh.items.map(\.since) == afterA.items.map(\.since))
        #expect(afterA.shown(at: clock.now + 240).tally.moving == 0)
    }

    /// 一件的两步在两台 Mac 上问：先问的那台没音信了，这件改按后问的那一步排到别的后面；没有新推送，岛上自己变成重新读时的样子。
    @Test func 一件里先问的那步到期_岛上的行按剩下的那步重排_同重新读时() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing), store = app.services.store
        let release = try await store.createTask("发版 1.5"), login = try await store.createTask("修登录")
        for (id, task, host) in [("notes", release.id, "mac-a"), ("login", login.id, "mac-b"), ("branch", release.id, "mac-c")] {
            let recorder = try await app.runtimeRecorder(on: host, boot: "test-boot")
            try await recorder.update(sessionID: id, state: .thinking, title: id)
            try await store.bindSession(id, to: store.createTask(id, under: task).id)
            try await recorder.update(sessionID: id, state: .waitingForUser, question: Question(promptID: id, kind: .confirm, text: "\(id)？"))
            clock.advance(.seconds(100))
        }
        func now() async throws -> CueNow {
            CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        }
        func rows(_ now: CueNow) -> [String] { now.items.map { "\($0.name) \($0.kind) \(Int($0.since.timeIntervalSince1970))" } }
        let sent = try JSONEncoder().encode(try ActivityPush.fitted(CueActivityState(now: try await now())))
        let snapshot = try JSONDecoder().decode(CueActivityState.self, from: sent).now
        #expect(snapshot.items.map(\.name) == ["发版 1.5", "修登录"] && snapshot.needsYou == 2 && snapshot.first?.detail == "notes？")
        for (seconds, names, detail) in [(310.0, ["修登录", "发版 1.5"], "login？"), (100, ["修登录", "发版 1.5"], "branch？"), (100, ["修登录", "发版 1.5"], nil)] {
            clock.advance(.seconds(seconds))
            let later = snapshot.shown(at: clock.now), fresh = try await now()
            #expect(later.items.map(\.name) == names && later.first?.detail == detail, "\(rows(later)) \(String(describing: later.first))")
            #expect(later.first == fresh.first && later.tally == fresh.tally)
            #expect(Set(rows(later)) == Set(rows(fresh)) && later.needsYou == later.items.count { $0.kind == .asks })
        }
    }

    @Test func 同一会话绑两任务只数一次子代理_一件等你回答及解除不漏另一件_到期归零() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing), workspace = Workspace(services: app.services), store = app.services.store
        let first = try await workspace.createTask("第一件", in: Project.defaultID)
        let sharedLeaf = try await store.createTask("共用会话", under: first.id)
        let gateLeaf = try await store.createTask("发布确认", under: first.id)
        let second = try await workspace.createTask("第二件", in: Project.defaultID)
        let secondShared = try await store.createTask("共用会话", under: second.id)
        let secondGate = try await store.createTask("另一处确认", under: second.id)
        // 那台宿主 Mac 这里不在跑：在跑的宿主会把同一会话上多出来的那件解绑（规则 3），这里看的是它收之前各台怎么数
        let recorder = try await store.runtimeRecorder(on: "worker", boot: "test-boot", minInterval: .zero, timing: clock.timing)
        try await recorder.update(sessionID: "shared", state: .thinking, title: "共享会话", subagents: [
            SubagentState(name: "builder", role: "工程师", phase: .known(.running)),
        ])
        try await store.bindSession("shared", to: sharedLeaf.id)
        // 一条会话同时归两件事只会来自两台设备离线时各绑一件（`bindSession` 会拒绝），宿主收到后解绑多出来的：这里直接写下另一台的那一笔
        try await store.linkCard(secondShared.id, toSession: "shared")
        func now() async throws -> CueNow {
            CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        }
        let both = try await now()
        #expect(both.advancing == 2 && both.tally.moving == 2 && both.subagents == 1)
        clock.advance(.seconds(240))
        let gate = try await app.runtimeRecorder(on: "gate-host", boot: "test-boot")
        let question = Question(promptID: "p", kind: .confirm, text: "发布吗？")
        try await gate.update(sessionID: "gate", state: .waitingForUser, title: "发布确认", question: question)
        try await store.bindSession("gate", to: gateLeaf.id)
        let held = try await now()
        #expect(held.advancing == 1 && held.subagents == 1 && held.agentCount == 2)
        try await gate.update(sessionID: "gate", state: .settled)
        let released = try await now()
        #expect(released.advancing == 2 && released.subagents == 1)
        try await gate.update(sessionID: "other-gate", state: .waitingForUser, title: "另一处确认", question: question)
        try await store.bindSession("other-gate", to: secondGate.id)
        let otherHeld = try await now()
        #expect(otherHeld.advancing == 1 && otherHeld.subagents == 1)
        try await gate.update(sessionID: "other-gate", state: .settled)
        #expect(try await now().subagents == 1)
        try await gate.update(sessionID: "gate", state: .waitingForUser, question: question)
        let snapshot = try await now()
        #expect(snapshot.shown(at: clock.now + 360).subagents == 0)
        #expect(snapshot.shown(at: clock.now + 600).advancing == 2 && snapshot.shown(at: clock.now + 600).subagents == 0)
        #expect(snapshot.shown(at: clock.now + 600).isLive && !snapshot.shown(at: clock.now + 600).hasConfirmedActivity)
    }

    #if os(macOS)
    @Test func 重开App只对账真实进程_无证据的旧报告不获得确认() async throws {
        let app = TestApp(), workspace = Workspace(services: app.services), store = app.services.store
        let recorder = try await app.runtimeRecorder(on: TestApp.hostID, boot: SystemBoot.id!)
        let process = Process(), input = Pipe()
        process.executableURL = URL(filePath: "/bin/cat")
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
        let identity = try #require(SessionProcess.running(pid: process.processIdentifier))
        for (id, evidence) in [("alive", identity), ("unknown", nil)] {
            let task = try await workspace.createTask(id, in: Project.defaultID)
            let writer = evidence == nil ? StateRecorder(store: store, hostID: TestApp.hostID, bootID: nil) : recorder
            try await writer.update(sessionID: id, state: .compacting, title: id, hosted: true, process: evidence)
            try await store.bindSession(id, to: task.id)
        }
        _ = app.relaunch()
        #expect(identity.isRunning)
        let alive = try #require(try await store.sessionItems(sessionIDs: ["alive"])["alive"]?.state)
        #expect(try await store.runtimeIsConfirmed(alive))
        #expect(alive.state == .known(.compacting))
        let unknown = try #require(try await store.sessionItems(sessionIDs: ["unknown"])["unknown"]?.state)
        #expect(try await !store.runtimeIsConfirmed(unknown))
        #expect(unknown.state == .known(.compacting) && workspace.shown(unknown, talk: nil).status == .unknown)
    }
    #endif
}
