import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 停下来等你的几件，不因为它的 Mac 睡了、关了就少；写好的回答留到它醒来再发，问的换了就不发。
@MainActor
@Suite(.releasesLibraries)
struct WaitsOfflineTests {
    private let branch = Question(promptID: "p1", kind: .select, text: "合到哪个分支？", options: ["main", "beta"])

    /// 各处写着几件等你：看板、会话条与手机侧栏、岛与小组件、角标与菜单栏。
    private func counts(_ app: TestApp, at now: Date) async throws -> [Int] {
        let page = try await SessionFeed.Page.read(from: app.services.store), pulse = Workspace(services: app.services).pulse
        let cue = CueNow(try await CueDigest.read(from: app.services.store), at: .always(at: now), local: .init(waiting: nil, here: nil))
        return [page.board.held.count, SessionRailRows(page.rail, pulse: pulse, at: .always(at: now)).waiting.count, cue.items.count { [.asks, .reply].contains($0.kind) }, cue.needsYou]
    }

    @Test func 等你的两件_它的Mac睡了或没了音信_各处一件不少() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing), store = app.services.store
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        _ = try await store.updateCueProfile {
            $0.hostID = "mac-a"
            $0.enabledAt = clock.now
        }
        for id in ["ask", "stuck", "running"] {
            try await recorder.update(sessionID: id, state: .thinking, title: id, times: SessionTimes(stateSince: clock.now, busySince: clock.now))
            try await store.bindSession(id, to: store.createTask(id).id)
        }
        try await recorder.update(sessionID: "ask", state: .waitingForUser, question: branch)
        try await recorder.update(sessionID: "stuck", state: .error, detail: "connection refused")
        _ = try await store.leaveToYou("stuck")
        let awake = try await counts(app, at: clock.now)
        #expect(awake == [2, 2, 2, 2], "\(awake)")

        clock.advance(.seconds(3600))
        let lost = try await counts(app, at: clock.now)
        #expect(lost == awake, "没了音信：\(lost)")
        try await store.recordMacPresence(host: "mac-a") { false }
        let asleep = try await counts(app, at: clock.now)
        #expect(asleep == awake, "说过再见：\(asleep)")
        #expect(try await store.sessionState("ask")?.answerableQuestion == branch, "写什么、选什么都还答得上")
    }

    @Test func 它睡着时写好的回答_没发出_重开App还在_醒来照发() async throws {
        let app = TestApp(), store = app.services.store, settings = app.services.settings
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "ask", state: .waitingForUser, title: "发版", question: branch)
        let session = try #require(try await store.sessionState("ask")), picked = DraftAnswer(prompt: "p1", picks: ["beta"])
        try await store.recordMacPresence(host: "mac-a") { false }
        let workspace = Workspace(services: app.services), box = settings.replyDraftBinding(for: session.id)
        settings.setDraftAnswer(picked, for: session.id)

        let send = { await workspace.answer(SessionAddress(session), Workspace.Answering(promptID: "p1", picks: ["beta"]) { _ in Issue.record("问的没换") }, from: box).value }
        await send()
        #expect(try await store.deliveryRequests(toSession: "ask").isEmpty)
        #expect(box.wrappedValue.answer == picked)

        settings.flush()
        #expect(AppSettings(defaults: app.preferences).draftAnswer(for: session.id) == picked)

        try await store.recordMacPresence(host: "mac-a", bootID: TestBoot.id) { true }
        await send()
        #expect(try await store.deliveryRequests(toSession: "ask").map(\.answer) == [Answer(promptID: "p1", value: .option("beta"), question: branch.text)])
        #expect(box.wrappedValue.answer == DraftAnswer(), "发出去了，草稿清掉")
    }

    @Test func 醒来时问的已经换了_写好的不发到新的一问上() async throws {
        let app = TestApp(), store = app.services.store, settings = app.services.settings
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "ask", state: .waitingForUser, title: "发版", question: branch)
        let session = try #require(try await store.sessionState("ask"))
        settings.setDraftAnswer(DraftAnswer(prompt: "p1", picks: ["main"]), for: session.id)
        let next = Question(promptID: "p2", kind: .select, text: "推到哪个远端？", options: ["main", "beta"])
        try await recorder.update(sessionID: "ask", state: .waitingForUser, question: next)

        var moved: Question??
        await Workspace(services: app.services).answer(
            SessionAddress(session), Workspace.Answering(promptID: "p1", picks: ["main"]) { moved = .some($0) }, from: settings.replyDraftBinding(for: session.id)).value
        #expect(moved == .some(next))
        #expect(try await store.deliveryRequests(toSession: "ask").isEmpty)
    }
}
