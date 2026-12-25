#if os(macOS)
import AppKit
import CueStore
import CueTestSupport
import SwiftUI
import Synchronization
import Testing
@testable import CuePad

/// 页面跟着库走（`observing`）：查询换来换去时，摆着的总是当前那个查询的结果。
@MainActor @Suite(.releasesLibraries)
struct ObservingTests {
    fileprivate nonisolated final class Gate: Sendable {
        private let entered = Mutex(false)
        private let release = DispatchSemaphore(value: 0)
        var isEntered: Bool { entered.withLock { $0 } }

        func hold() {
            entered.withLock { $0 = true }
            release.wait()
        }

        func open() { release.signal() }
    }

    @Observable fileprivate final class Search {
        var query = "a"
        var shown: String?
    }

    fileprivate struct Results: View {
        let store: CueStore
        @Bindable var search: Search
        let gate: Gate

        var body: some View {
            Text(search.shown ?? "")
                .observing(store, id: search.query, into: $search.shown, onError: { _ in }) { [query = search.query, gate] store in
                    _ = try store.cards(in: Project.defaultID)
                    if query == "ab" { gate.hold() }
                    return "\(query) 的结果"
                }
        }
    }

    @Test func 查询改了又改回来_前一个还没读完_摆着的仍是当前查询的结果() async throws {
        let fixture = try Fixture(), search = Search(), gate = Gate()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Results(store: fixture.store, search: search, gate: gate))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await eventually("a 的结果") { search.shown == "a 的结果" }

        search.query = "ab"
        try await eventually("ab 读到一半") { gate.isEntered }
        search.query = "a"
        await quietPeriod(.milliseconds(300))
        gate.open()
        await quietPeriod(.seconds(1))
        #expect(search.shown == "a 的结果")
    }
}
#endif
