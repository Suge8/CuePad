#if os(macOS)
import CueAgent
import CueStore
import Foundation
import Testing
@testable import CuePad

/// 作答时会话问的刚换成下一问（Agent 并发调工具，答完一条下一条当场顶上来）：答的只能是看过的那一问。
@Suite(.releasesLibraries)
struct AnswerMovedTests {
    let rig = TestApp()
    var services: AppServices { rig.services }
    var store: CueStore { services.store }
    let first = Question(promptID: "perm-1", kind: .select, text: "bash · rm -rf build/", options: ["允许", "总是允许", "拒绝"])
    let second = Question(promptID: "perm-2", kind: .select, text: "bash · git push --force origin main", options: ["允许", "总是允许", "拒绝"])

    @Test func Cue答的时候问题刚换_没答到新问题上_被告知现在的这一问() async throws {
        let host = services.hostID
        try await store.recordMacPresence(host: host) { true }
        try await store.updateCueProfile {
            $0.hostID = host
            $0.enabledAt = .now
        }
        let recorder = StateRecorder(store: store, hostID: host)
        try await recorder.update(sessionID: "s1", state: .waitingForUser, title: "清理", question: first)
        try await store.setTier(.full, of: "s1")
        let cue = CueTools(store: store, wait: 0)

        let peek = try #require(await cue.call("task", ["action": "peek", "session": "清理"]))
        let seen = String(try #require(peek.text.firstMatch(of: /\[问题 (\w+)\] bash · rm -rf/)).1)
        try await recorder.update(sessionID: "s1", state: .waitingForUser, question: second)

        let stale = try #require(await cue.call("task", ["action": "say", "session": "清理", "question": seen, "text": "允许"]))
        #expect(stale.isError)
        #expect(stale.text.contains("[问题 \(try #require(second.tag))] bash · git push --force origin main"), "\(stale.text)")
        let unseen = try #require(await cue.call("task", ["action": "say", "session": "清理", "text": "允许"]))
        #expect(unseen.isError)
        #expect(try await store.deliveryRequests(toSession: "s1").isEmpty)

        let looked = try #require(await cue.call("task", ["action": "say", "session": "清理", "question": second.tag ?? "", "text": "拒绝"]))
        #expect(!looked.isError, "\(looked.text)")
        #expect(try await store.deliveryRequests(toSession: "s1").map(\.answer) == [Answer(promptID: "perm-2", value: .option("拒绝"), question: second.text)])
    }

    @Test func 回复框答的时候问题刚换_这句没发出_留在框里_仍算答原来那一问() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac")
        let named = Question(promptID: "name-1", kind: .text, text: "新分支叫什么？")
        let next = Question(promptID: "name-2", kind: .text, text: "要推到哪个远端？")
        try await recorder.update(sessionID: "s", state: .waitingForUser, title: "rename", question: named)
        let session = try #require(try await store.allSessionStates().first)
        let box = services.settings.replyDraftBinding(for: session.id)
        box.wrappedValue = ComposerDraft(text: "feature/login", answer: DraftAnswer(prompt: "name-1"))
        let workspace = Workspace(services: services)
        try await recorder.update(sessionID: "s", state: .waitingForUser, question: next)

        await workspace.answer(SessionAddress(session), Workspace.Answering(question: named), from: box).value
        #expect(box.wrappedValue.text == "feature/login")
        #expect(box.wrappedValue.answer.prompt == "name-1", "退回来的仍算答原来那一问的")
        #expect(workspace.notice == nil)
        #expect(try await store.deliveryRequests(toSession: "s").isEmpty)

        box.wrappedValue.answer.prompt = "name-2"
        await workspace.answer(SessionAddress(session), Workspace.Answering(question: next), from: box).value
        #expect(try await store.deliveryRequests(toSession: "s").map(\.answer) == [Answer(promptID: "name-2", value: .text("feature/login"), question: next.text)])
    }

    @Test func 选好的发出时问题刚换_他又给新的一问选了_退回来的写进框里_两样都在() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac")
        try await recorder.update(sessionID: "s", state: .waitingForUser, title: "清理", question: second)
        let session = try #require(try await store.allSessionStates().first), settings = services.settings, workspace = Workspace(services: services)
        settings.pick(DraftAnswer.Picked(prompt: "perm-1", picks: ["允许"], said: "允许"), for: session.id)

        let sending = workspace.answer(SessionAddress(session), Workspace.Answering(question: first, picks: ["允许"]), from: settings.replyDraftBinding(for: session.id))
        let since = DraftAnswer.Picked(prompt: "perm-2", picks: ["拒绝"], said: "拒绝")
        settings.pick(since, for: session.id)
        await sending.value
        #expect(settings.replyDraft(for: session.id).text == "允许")
        #expect(settings.draftAnswer(for: session.id) == DraftAnswer(prompt: "perm-1", picked: since))
        #expect(try await store.deliveryRequests(toSession: "s").isEmpty)
    }
}
#endif
