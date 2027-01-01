#if os(macOS)
import SwiftUI

@Observable
final class MacPages {

    private(set) var kept: [Route] = []

    private(set) var leaving: Route?

    /// 最后露过的那一页
    private(set) var shown: Route?

    @ObservationIgnored private var lastSeen: [Route: Int] = [:]
    @ObservationIgnored private var visits = 0
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    static let keptPages = 4

    func visit(from left: Route?, to page: Route?) {
        if let left { keep(left) }
        if let page { keep(page) }
        if let last = page ?? left, last != shown { shown = last }
        guard let left, left != page else { return }
        leaving = left
        Task { [weak self] in
            await NextFrame.wait()
            await NextFrame.wait()
            if self?.leaving == left { self?.leaving = nil }
        }
    }

    private func keep(_ page: Route) {
        visits += 1
        lastSeen[page] = visits
        guard !kept.contains(page) else { return }
        kept.append(page)
        if kept.count > Self.keptPages + 2 { trim() } else { scheduleTrim() }
    }

    func premount(_ page: Route) {
        if !kept.contains(page) { kept.append(page) }
    }

    func isPremounted(_ page: Route) -> Bool { lastSeen[page] == nil }

    func forget(where gone: (Route) -> Bool) {
        if kept.contains(where: gone) { kept.removeAll(where: gone) }
        if let last = shown, gone(last) { shown = nil }
    }

    private func scheduleTrim() {
        trimTask?.cancel()
        trimTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.trim()
        }
    }

    private func trim() {
        let stale = kept.filter { $0 != shown }.sorted { lastSeen[$0, default: 0] < lastSeen[$1, default: 0] }.prefix(max(0, kept.count - Self.keptPages))
        if !stale.isEmpty { kept.removeAll { stale.contains($0) } }
    }
}
#endif
