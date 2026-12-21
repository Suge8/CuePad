import CueStore
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct AnswerSurvivesTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    @Test func 作答后别的请求发进同一会话_作答请求还找得到() async throws {
        let recorder = try await app.runtimeRecorder(on: "mac")
        let question = Question(promptID: "p-1", kind: .select, text: "要覆盖吗？", options: ["覆盖", "另存"])
        try await recorder.update(sessionID: "s", state: .waitingForUser, title: "homepage", question: question)
        let session = try #require(try await store.cueWaiting().first).session

        let request = try await app.services.answer(.option("另存"), to: question, in: session)
        try await store.requestDelivery("顺便把 Atom 也输出", to: session.target, on: "mac")
        #expect(try await store.deliveryRequests(toSession: "s").map(\.mode.known) == [.answer, .send])
        app.services.sessionFeed.apply(try await SessionFeed.Page.read(from: store), at: .always())

        #expect(app.services.sessionFeed.answer(to: session)?.id == request.id)
    }
}

