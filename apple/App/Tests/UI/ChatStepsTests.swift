#if os(iOS)
import CueStore
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct ChatStepsTests {
    @Test func 打开停在最新回答的第一句_再到末尾_一条条回到自己说过的_再回最新() async throws {
        let app = TestApp()
        let store = app.services.store
        try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "atlas", state: .settled, title: "atlas")
        let session = try #require(try await store.allSessionStates().first)
        let start = Date.now.addingTimeInterval(-3600)
        let messages = ["苹果", "香蕉", "西瓜"].enumerated().flatMap { index, fruit in
            let at = start.addingTimeInterval(Double(index) * 60), filler = Array(repeating: "这一段是用来占地方的。", count: 40).joined(separator: "\n\n")
            return [
                ChatMessage(sessionID: "atlas", entryID: "u\(index)", seq: Int64(index * 2 + 1), role: .user, text: "问一下\(fruit)", at: at),
                ChatMessage(sessionID: "atlas", entryID: "p\(index)", seq: Int64(index * 2 + 2), role: .pi, text: "\(fruit)是这样的\n\n\(filler)\n\n\(fruit)答完了", at: at.addingTimeInterval(30)),
            ]
        }
        try await store.writeTranscript(SessionTranscript(sessionID: "atlas", messages: messages, recap: Recap()))

        let workspace = Workspace(services: app.services)
        workspace.setLayout(.narrow)
        let window = try ShownWindow(NarrowRoot().panelHost().modifier(PaletteProvider()).environment(workspace).environment(app.services))
        defer { window.close() }
        workspace.openSession(session.id, sessionID: "atlas")
        try await eventually("停在第一句") { await window.shows("西瓜是这样的") && window.button("你的上一条") != nil }
        workspace.stepChat(.latest, focused: nil)
        try await eventually("到末尾") { await window.shows("西瓜答完了") }

        for fruit in ["西瓜", "香蕉", "苹果"] {
            workspace.stepChat(.previous, focused: nil)
            try await eventually("回到问\(fruit)那句") { await window.shows("问一下\(fruit)") }
        }
        workspace.stepChat(.latest, focused: nil)
        try await eventually("回到最新") { await window.shows("西瓜答完了") }
    }
}
#endif
