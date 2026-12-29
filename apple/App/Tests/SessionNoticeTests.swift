import CueStore
import CueSync
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SessionNoticeTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    private func recorder() -> StateRecorder { StateRecorder(store: store, hostID: "mac") }

    private func live() async throws -> [SessionListItem] {
        app.services.sessionFeed.apply(try await SessionFeed.Page.read(from: store), at: .always())
        return app.services.sessionFeed.live
    }

    @Test func 第一次读到只记基线_做完了等这一轮的回答读到才提示一次_提示里是这一轮说的话() async throws {
        let recorder = recorder()
        var tracker = SessionAlertTracker()
        try await recorder.update(sessionID: "s1", state: .thinking, title: "homepage", turnStartedAt: .now)
        #expect(tracker.alerts(for: try await live(), cue: .off, since: .distantPast).isEmpty)

        try await recorder.update(sessionID: "s1", state: .settled)
        #expect(tracker.alerts(for: try await live(), cue: .off, since: .distantPast).isEmpty)
        let recap = Recap(lastPrompt: "修首页", lastReply: "## 结论\n**修好了**，`feed.xml` 没动。\n\n```\nswift test\n```\n- 测试全过", answeredAt: .now)
        try await store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [], recap: recap))
        let settled = try await live()
        let done = tracker.alerts(for: settled, cue: .off, since: .distantPast)
        #expect(done.map(\.kind) == [.awaitsReply] && done.first?.content.body.hasPrefix("修好了") == true)
        #expect(done.first?.session == settled.first?.id)
        #expect(tracker.alerts(for: settled, cue: .off, since: .distantPast).isEmpty)

        let question = Question(promptID: "p", kind: .select, text: "要覆盖 feed.xml 吗？\n会丢掉手写的条目", options: ["覆盖", "取消"])
        try await recorder.update(sessionID: "s1", state: .waitingForUser, question: question)
        let waiting = try #require(tracker.alerts(for: try await live(), cue: .off, since: .distantPast).first)
        #expect(waiting.kind == .waitingForUser && waiting.content.body.hasPrefix("要覆盖 feed.xml 吗"))
    }

    @Test func 歇下后回答还没读到就又动起来_不提示() async throws {
        let recorder = recorder()
        var tracker = SessionAlertTracker()
        try await recorder.update(sessionID: "s1", state: .thinking, title: "homepage", turnStartedAt: .now)
        _ = tracker.alerts(for: try await live(), cue: .off, since: .distantPast)
        try await recorder.update(sessionID: "s1", state: .settled)
        _ = tracker.alerts(for: try await live(), cue: .off, since: .distantPast)

        try await recorder.update(sessionID: "s1", state: .thinking, turnStartedAt: .now)
        try await store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [], recap: Recap(lastPrompt: "修首页", lastReply: "修好了", answeredAt: .now)))
        #expect(tracker.alerts(for: try await live(), cue: .off, since: .distantPast).isEmpty)
    }

    @Test func 回到前台之前就发生的转换不补报_之后的照常提示() async throws {
        let recorder = recorder()
        var tracker = SessionAlertTracker()
        let start = Date(timeIntervalSinceNow: -600)
        try await recorder.update(sessionID: "s1", state: .thinking, title: "notes", times: SessionTimes(stateSince: start, busySince: start))
        _ = tracker.alerts(for: try await live(), cue: .off, since: .distantPast)

        let away = start.addingTimeInterval(60), active = start.addingTimeInterval(120)
        try await recorder.update(sessionID: "s1", state: .settled, times: SessionTimes(stateSince: away, busySince: nil))
        #expect(tracker.alerts(for: try await live(), cue: .off, since: active).isEmpty)

        let again = active.addingTimeInterval(10)
        try await recorder.update(sessionID: "s1", state: .thinking, times: SessionTimes(stateSince: again, busySince: again), turnStartedAt: again)
        _ = tracker.alerts(for: try await live(), cue: .off, since: active)
        try await store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [], recap: Recap(lastPrompt: "记一下", lastReply: "记好了", answeredAt: again.addingTimeInterval(5))))
        try await recorder.update(sessionID: "s1", state: .settled, times: SessionTimes(stateSince: active.addingTimeInterval(20), busySince: nil))
        #expect(tracker.alerts(for: try await live(), cue: .off, since: active).map(\.kind) == [.awaitsReply])
    }

    // MARK: 早就停下的不当成新的一停

    @Test func 歇着时压缩完又歇下_不算新一轮_不提示也不推_又做完一轮照常提示() async throws {
        let recorder = recorder()
        var tracker = SessionAlertTracker()
        func alerts() async throws -> [AlertKind] {
            let live = try await live()
            return tracker.alerts(for: live, cue: .off).map(\.kind)
        }
        try await answered("s1", by: recorder)
        #expect(try await alerts().isEmpty)
        let settled = try #require(try await store.sessionState("s1"))

        await nextMillisecond()
        try await recorder.update(sessionID: "s1", state: .compacting)
        #expect(try await alerts().isEmpty)
        try await recorder.update(sessionID: "s1", state: .settled, times: SessionTimes(stateSince: settled.stateSince, busySince: nil))
        #expect(try await alerts().isEmpty)
        #expect(try await store.sessionState("s1")?.notify == nil)

        await nextMillisecond()
        try await answered("s1", by: recorder)
        #expect(try await alerts() == [.awaitsReply], "两次读取之间开工又做完的一轮也认得出")
    }

    private func cueOnDuty() async throws {
        _ = try await store.updateCueProfile {
            $0.hostID = "mac"
            $0.enabledAt = .now
        }
        try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    }

    private func answered(_ session: String, by recorder: StateRecorder, opener: TurnOpener? = nil) async throws {
        try await recorder.update(sessionID: session, state: .thinking, title: session, turnStartedAt: .now, turnOpener: opener)
        try await recorder.update(sessionID: session, state: .settled)
        try await store.writeTranscript(SessionTranscript(sessionID: session, messages: [], recap: Recap(lastPrompt: "修首页", lastReply: "修好了", answeredAt: .now)))
    }

    @Test func Cue值班时_改成自己来_Cue才上岗_都不把早停下的会话再提示一遍() async throws {
        let recorder = StateRecorder(store: store, hostID: "mac", bootID: TestBoot.id)
        var tracker = SessionAlertTracker()
        func alerts() async throws -> [String] {
            let live = try await live()
            return tracker.alerts(for: live, cue: app.services.sessionFeed.cue).map(\.name.title)
        }
        try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
        try await answered("早停下的", by: recorder)
        #expect(try await alerts().isEmpty, "第一次读到只记基线")
        try await cueOnDuty()
        #expect(try await alerts().isEmpty, "Cue 上岗，不是它又停了一次")

        try await store.setTier(.push, of: "早停下的")
        #expect(try await alerts().isEmpty)
        try await store.setTier(.yours, of: "早停下的")
        #expect(try await alerts().isEmpty, "改档位，不是它又停了一次")

        try await answered("早停下的", by: recorder)
        #expect(try await alerts() == ["早停下的"], "又停了一次照常提示")
        #expect(try await alerts().isEmpty)

        try await store.setTier(.push, of: "早停下的")
        #expect(try await alerts().isEmpty)
        try await store.leaveToYou("早停下的")
        #expect(try await alerts() == ["早停下的"], "Cue 亲手留给他的照常提示")

        await nextMillisecond()
        try await answered("早停下的", by: recorder, opener: TurnOpener(delivery: UUID(), cue: false))
        #expect(try await alerts() == ["早停下的"], "他开的那一轮停下，当场提示")
        try await store.leaveToYou("早停下的")
        #expect(try await alerts().isEmpty, "Cue 之后留给他的还是那一停，不再提示一遍")

        try await store.setTier(.full, of: "早停下的")
        await nextMillisecond()
        try await recorder.update(sessionID: "早停下的", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: UUID(), cue: false))
        try await recorder.update(sessionID: "早停下的", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "继续？"))
        #expect(try await alerts() == ["早停下的"], "他开的那一轮在问，当场提示")
        try await store.leaveToYou("早停下的")
        #expect(try await alerts().isEmpty, "Cue 之后留给他的还是那一问，不再提示一遍")
    }

    #if os(macOS)
    @Test func 改成自己来不往手机推_Cue留给他的照推() async throws {
        let recorder = StateRecorder(store: store, hostID: app.services.hostID, bootID: TestBoot.id)
        try await cueOnDuty()
        try await store.recordMacPresence(host: app.services.hostID, bootID: TestBoot.id) { true }
        for session in ["改档位的", "留给他的", "他自己来的"] { try await recorder.update(sessionID: session, state: .thinking, title: session, turnStartedAt: .now) }
        for session in ["改档位的", "留给他的"] {
            try await store.setTier(.push, of: session)
            try await answered(session, by: recorder)
        }
        func flags() async throws -> [String: String?] {
            Dictionary(uniqueKeysWithValues: try await store.allSessionStates().map { ($0.sessionID, $0.notify?.rawValue) })
        }
        app.services.startSessionFeed()
        app.services.startAlerts()
        await quietPeriod(.milliseconds(300))

        try await store.setTier(.yours, of: "改档位的")
        await quietPeriod(.milliseconds(300))
        try await answered("他自己来的", by: recorder)
        try await store.leaveToYou("留给他的")
        try await eventually("该推的两条都记上") { try await flags().filter { $0.value == "awaitsReply" }.count >= 2 }
        await quietPeriod(.milliseconds(300))
        let flagged = try await flags()
        #expect(flagged == ["改档位的": nil, "留给他的": "awaitsReply", "他自己来的": "awaitsReply"])
    }
    #endif

    #if os(iOS)
    // MARK: 正看着

    @Test func 开着那个会话时不弹提示_别处照弹() {
        let session = UUID()
        let workspace = Workspace(services: app.services)
        #expect(workspace.showsAlert(about: session))
        workspace.push(.search)
        #expect(workspace.showsAlert(about: session))
        workspace.push(.session(UUID()))
        #expect(workspace.showsAlert(about: session))
        workspace.path = [.session(session)]
        #expect(!workspace.showsAlert(about: session))
        workspace.select(.cue)
        workspace.push(.session(session))
        #expect(!workspace.showsAlert(about: session))
    }

    @Test func 进了提示说的那个会话_横幅撤下_别的提示留着() {
        let session = UUID()
        let workspace = Workspace(services: app.services)
        let banner = Workspace.Notice(text: Dotted("notes 新回复", "记好了"), next: .go(.session(session)))
        let other = Workspace.Notice(text: Dotted("已复制"))
        #expect(workspace.keeps(banner) && workspace.keeps(other))

        workspace.show(.session(session))
        #expect(!workspace.keeps(banner) && workspace.keeps(other))
    }
    #endif
}
