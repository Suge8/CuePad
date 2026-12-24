#if os(iOS)
import CueStore
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct ChatStepsTests {
    @Test func 从最新一条条回到自己说过的_再回最新() async throws {
        let app = TestApp()
        let store = app.services.store
        try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "atlas", state: .settled, title: "atlas")
        let session = try #require(try await store.allSessionStates().first)
        let start = Date.now.addingTimeInterval(-3600)
        let messages = ["苹果", "香蕉", "西瓜"].enumerated().flatMap { index, fruit in
            let at = start.addingTimeInterval(Double(index) * 60), filler = Array(repeating: "这一段是用来占地方的。", count: 40).joined(separator: "\n\n")
            return [
                ChatMessage(sessionID: "atlas", entryID: "u\(index)", seq: Int64(index * 2 + 1), role: .user, text: "问一下\(fruit)", at: at),
                ChatMessage(sessionID: "atlas", entryID: "p\(index)", seq: Int64(index * 2 + 2), role: .pi, text: filler + "\n\n\(fruit)答完了", at: at.addingTimeInterval(30)),
            ]
        }
        try await store.writeTranscript(SessionTranscript(sessionID: "atlas", messages: messages, recap: Recap()))

        let workspace = Workspace(services: app.services)
        workspace.setLayout(.narrow)
        workspace.openSession(session.id, sessionID: "atlas")
        let page = NavigationStack { SessionPage(SessionRoute(id: session.id, sessionID: "atlas")) }
        let window = try ShownWindow(page.panelHost().modifier(PaletteProvider()).environment(workspace).environment(app.services))
        defer { window.close() }
        try await eventually("停在最新处") { try window.text().contains("西瓜答完了") }

        for fruit in ["西瓜", "香蕉", "苹果"] {
            workspace.stepChat(.previous, focused: nil)
            try await eventually("回到问\(fruit)那句") { try window.text().contains("问一下\(fruit)") }
        }
        workspace.stepChat(.latest, focused: nil)
        try await eventually("回到最新") { try window.text().contains("西瓜答完了") }
    }
}
#endif
