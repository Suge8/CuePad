import CueStore
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct AnswerSurvivesTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    @Test func 作答后别的请求发进同一会话_提问框仍画着已答() async throws {
        let recorder = try await app.runtimeRecorder(on: "mac")
        let question = Question(promptID: "p-1", kind: .select, text: "要覆盖吗？", options: ["覆盖", "另存"])
        try await recorder.update(sessionID: "s", state: .waitingForUser, title: "homepage", question: question)
        let session = try #require(try await store.cueWaiting().first).session

        let workspace = Workspace(services: app.services)
        await workspace.answer(
            SessionAddress(session), Workspace.Answering(question: question, picks: ["另存"], tapped: true), from: app.services.settings.replyDraftBinding(for: session.id)).value
        try await store.requestDelivery("顺便把 Atom 也输出", to: session.target, on: "mac")
        #expect(try await store.deliveryRequests(toSession: "s").map(\.mode.known) == [.answer, .send])

        let request = try await store.deliveryRequests(toSession: "s").last { $0.answer?.promptID == "p-1" }
        let ask = AskState(question, request: request, flying: nil, picked: nil, at: .always())
        #expect(ask.answered && ask.picks == ["另存"])
    }
}

