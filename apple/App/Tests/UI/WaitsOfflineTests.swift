import CueStore
import CueTestSupport
import Foundation
import SwiftUI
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
        let cue = try await self.now(app, at: now)
        return [page.board.held.count, SessionRailRows(page.rail, pulse: pulse, at: .always(at: now)).waiting.count, cue.items.count { [.asks, .reply].contains($0.kind) }, cue.needsYou]
    }

    private func now(_ app: TestApp, at date: Date) async throws -> CueNow {
        CueNow(try await CueDigest.read(from: app.services.store), at: .always(at: date), local: .init(waiting: nil, here: nil))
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

        try await recorder.update(sessionID: "cued", state: .waitingForUser, title: "cued", question: branch)
        try await store.bindSession("cued", to: store.createTask("cued").id)
        try await store.setTier(.full, of: "cued")
        let island = try await now(app, at: clock.now)
        clock.advance(.seconds(3600))
        let lost = try await counts(app, at: clock.now)
        #expect(lost == awake, "没了音信：\(lost)")
        #expect(island.shown(at: clock.now).items.map(\.kind) == (try await now(app, at: clock.now)).items.map(\.kind), "岛自己到点变成的，与到点重读一样")
        try await store.recordMacPresence(host: "mac-a") { false }
        let asleep = try await counts(app, at: clock.now)
        #expect(asleep == awake, "说过再见：\(asleep)")
        #expect(try await store.sessionState("ask")?.answerableQuestion == branch, "写什么、选什么都还答得上")
    }

    @Test func 它睡着时写好的回答_没发出_重开App还在_醒来照发() async throws {
        let app = TestApp(), store = app.services.store, settings = app.services.settings
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "ask", state: .waitingForUser, title: "发版", question: branch)
        let session = try #require(try await store.sessionState("ask")), picked = DraftAnswer.Picked(prompt: "p1", picks: ["beta"], said: "beta")
        try await store.recordMacPresence(host: "mac-a") { false }
        let workspace = Workspace(services: app.services), box = settings.replyDraftBinding(for: session.id)
        settings.pick(picked, for: session.id)

        let send = { await workspace.answer(SessionAddress(session), Workspace.Answering(question: branch, picks: ["beta"]), from: box).value }
        await send()
        #expect(try await store.deliveryRequests(toSession: "ask").isEmpty)
        #expect(box.wrappedValue.answer.picked == picked)

        settings.flush()
        #expect(AppSettings(defaults: app.preferences, soundsByDefault: false).draftAnswer(for: session.id).picked == picked)

        try await store.recordMacPresence(host: "mac-a", bootID: TestBoot.id) { true }
        await send()
        #expect(try await store.deliveryRequests(toSession: "ask").map(\.answer) == [Answer(promptID: "p1", value: .option("beta"), question: branch.text)])
        #expect(box.wrappedValue.answer == DraftAnswer(), "发出去了，草稿清掉")
    }

    @Test func 选好一项又补一句_两样一起发() async throws {
        let app = TestApp(), store = app.services.store
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        let open = Question(promptID: "p1", kind: .select, text: "合到哪个分支？", options: ["main", "beta"], allowsOther: true)
        try await recorder.update(sessionID: "ask", state: .waitingForUser, title: "发版", question: open)
        let session = try #require(try await store.sessionState("ask")), box = app.services.settings.replyDraftBinding(for: session.id)
        box.wrappedValue = ComposerDraft(text: "顺便打个 tag", answer: DraftAnswer(prompt: "p1"))
        await Workspace(services: app.services).answer(SessionAddress(session), Workspace.Answering(question: open, picks: ["beta"]), from: box).value
        #expect(try await store.deliveryRequests(toSession: "ask").map(\.answer?.value) == [.text("beta\n顺便打个 tag")])
    }

    @Test func 它睡着时把那件点完成_数里没有它_那一行也不再写等你() async throws {
        let app = TestApp(), store = app.services.store
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "ask", state: .waitingForUser, title: "发版", question: branch)
        let task = try await store.createTask("发版")
        try await store.bindSession("ask", to: task.id)
        try await store.recordMacPresence(host: "mac-a") { false }
        app.services.startSessionFeed()
        let workspace = Workspace(services: app.services)
        try await eventually("那一行写着等你") { app.services.sessionFeed.live.first.map { workspace.shown($0).status } == .asking }

        try await store.setStatus(task.id, .done)
        try await eventually("数里没有它") { app.services.sessionFeed.board.held.isEmpty }
        #expect(app.services.sessionFeed.live.first.map { workspace.shown($0).status } != .asking)
    }
}

#if os(iOS)
/// 写好的回答只答它写给的那一问：按真界面上的钮走。
@MainActor
@Suite(.releasesLibraries, .serialized)
struct StrayAnswerTests {
    let app = TestApp()
    var store: CueStore { app.services.store }
    var settings: AppSettings { app.services.settings }
    private let branch = Question(promptID: "p1", kind: .select, text: "合到哪个分支？", options: ["main", "beta"], allowsOther: true)

    /// 开着那条会话的那一页。
    private func asking(_ question: Question, _ run: (StateRecorder, SessionState, Workspace, ShownWindow) async throws -> Void) async throws {
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "ask", state: .waitingForUser, title: "发版", question: question)
        let session = try #require(try await store.sessionState("ask")), workspace = Workspace(services: app.services)
        app.services.startSessionFeed()
        workspace.setLayout(.narrow)
        let shown = try ShownWindow(NarrowRoot().panelHost().modifier(PaletteProvider()).environment(workspace).environment(app.services))
        defer { shown.close() }
        workspace.openSession(session.id, sessionID: session.sessionID)
        try await eventually("问的那句出来了") { await shown.shows(question.text) }
        try await run(recorder, session, workspace, shown)
    }

    private func press(_ label: String, _ shown: ShownWindow) async throws {
        try await eventually("按「\(label)」") { shown.button(label)?.accessibilityActivate() == true }
    }

    private func answers() async throws -> [Answer] { try await store.deliveryRequests(toSession: "ask").compactMap(\.answer) }

    @Test func 题换了_写给上一问的不发_离开再回来还说明_点照样发才发() async throws {
        try await asking(branch) { recorder, session, workspace, shown in
            settings.setReplyDraft(ComposerDraft(text: "release-1.5", answer: DraftAnswer(prompt: "p1")), for: session.id)
            try await eventually("能发") { shown.button("回答") != nil && shown.button("仍然发送") == nil }
            try await recorder.update(sessionID: "ask", state: .waitingForUser, question: Question(promptID: "p2", kind: .text, text: "标签叫什么？"))
            try await eventually("说明不是答这一问的") { shown.button("仍然发送") != nil }
            _ = shown.button("回答")?.accessibilityActivate()

            workspace.path = []
            try await eventually("离开了") { shown.button("仍然发送") == nil }
            workspace.openSession(session.id, sessionID: session.sessionID)
            try await eventually("回来还说明") { shown.button("仍然发送") != nil }
            #expect(try await answers().isEmpty, "没点照样发就发出去了")

            try await press("仍然发送", shown)
            try await eventually("他点了才发") { try await answers() == [Answer(promptID: "p2", value: .text("release-1.5"), question: "标签叫什么？")] }
        }
    }

    @Test func 盖着的一层撤走时不认点按() async throws {
        try await asking(Question(promptID: "p1", kind: .select, text: "删除目录吗？", options: ["允许删除", "拒绝"])) { _, session, workspace, shown in
            workspace.sidebarOpen = true
            try await eventually("侧栏盖住") { shown.button("允许删除") == nil }
            await quietPeriod(.seconds(1))

            let uncovered = ContinuousClock.now
            workspace.sidebarOpen = false
            try await press("允许删除", shown)
            await app.services.sendOrder.enqueue(SendingTarget(session)) {}.value
            let early = try await answers()
            guard uncovered.duration(to: .now) < .milliseconds(500) else { try Test.cancel("机器太忙，点下去时已过了不认点按的那一会儿") }
            #expect(early.isEmpty)

            await quietPeriod(.seconds(2))
            try await press("允许删除", shown)
            try await eventually("停稳了照常能答") { try await answers().map(\.value) == [.option("允许删除")] }
        }
    }

    @Test func 题没了_选好的那项不会不声不响地没了() async throws {
        try await asking(branch) { recorder, session, _, shown in
            settings.pick(DraftAnswer.Picked(prompt: "p1", picks: ["beta"], said: "beta"), for: session.id)
            try await recorder.update(sessionID: "ask", state: .thinking)
            try await eventually("留在框里、写明那一问不在了") { shown.button("仍然发送") != nil && settings.replyDraft(for: session.id).text == "beta" }
            #expect(try await store.deliveryRequests(toSession: "ask").isEmpty)
        }
    }

    @Test(arguments: [(allowsOther: false, multiple: false), (true, false), (true, true)])
    func 它问之前先写了半句_选好的照发_那半句不混进去_留着(allowsOther: Bool, multiple: Bool) async throws {
        try await asking(Question(promptID: "p1", kind: .select, text: "合到哪个分支？", options: ["main", "beta"], allowsOther: allowsOther, multiple: multiple)) { _, session, _, shown in
            settings.setReplyDraft(ComposerDraft(text: "顺便看下日志"), for: session.id)
            if multiple { try await press("beta", shown) } else { settings.pick(DraftAnswer.Picked(prompt: "p1", picks: ["beta"], said: "beta"), for: session.id) }
            try await press("回答", shown)
            try await eventually("只发选好的") { try await answers().map(\.value) == [multiple ? .options(["beta"]) : .option("beta")] }
            #expect(settings.replyDraft(for: session.id).text == "顺便看下日志")
        }
    }

    @Test func 回答没送到_重写一句一点就发() async throws {
        try await asking(Question(promptID: "p1", kind: .text, text: "新分支叫什么？")) { _, session, _, shown in
            let box = settings.replyDraftBinding(for: session.id)
            box.wrappedValue = ComposerDraft(text: "feature/a", answer: DraftAnswer(prompt: "p1"))
            try await press("回答", shown)
            try await eventually("第一次写进库") { try await answers().count == 1 }
            let executor = DeliveryExecutor(store: store, hostID: "mac-a", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(.verbatim("没送到")) }
            try await executor.start()
            try await eventually("界面写着没送到") { await shown.shows("没送到") }
            await executor.stop()

            try #require(shown.field()).insertText("feature/b")
            try await press("回答", shown)
            try await eventually("一点就发") { try await answers().map(\.value) == [.text("feature/a"), .text("feature/b")] }
        }
    }
}
#endif
