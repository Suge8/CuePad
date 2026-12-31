import CueStore
import CueText
import SwiftUI

/// 一张卡的正文编辑。库里那份是唯一的事实，会话、命令行、别的设备随时会改它；编辑器只记自己是从哪一版（`base`）改起的。
/// 打字与库里的变动走同一步（`settle`）：把手上的字连同 `base` 交给库，库合好了交回来。没改过就是跟上新内容、不写；改过的合进去（`CueStore.saveBody`）。
/// 整页编辑与还没发出去的那件任务（标题是首段、同一个编辑器写，`titled`）共用这一份，各自只管怎么摆。
/// 手机进入后台时由壳层等它落盘（之后 App 可能被系统结束，离开页面的 onDisappear 不会再来）。
@Observable
final class CardEditing {
    let cardID: UUID
    @ObservationIgnored let handle = Handle()
    private(set) var text: String
    @ObservationIgnored let workspace: Workspace
    @ObservationIgnored private let titled: Bool
    @ObservationIgnored private var base: String
    @ObservationIgnored private var autosave: Autosave!
    @ObservationIgnored private var watching: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private var flushToken: UUID?
    #endif

    #if os(macOS)
    typealias Handle = EditorHandle
    #else
    typealias Handle = IOSEditorHandle
    #endif

    init(_ card: Card, titled: Bool = false, workspace: Workspace) {
        cardID = card.id
        text = Self.opening(card, titled: titled, in: workspace)
        let unsaved = workspace.unsavedBodies.removeValue(forKey: card.id)
        base = unsaved?.base ?? card.body
        self.titled = titled
        self.workspace = workspace
        let autosave = Autosave(save: { [weak self] in try await self?.settle() }, onError: { workspace.fail($0) })
        self.autosave = autosave
        if unsaved != nil { autosave.changed() }
        watching = Task { [weak self, store = workspace.services.store, id = card.id, body = card.body] in
            do {
                for try await case let body? in store.observe(after: .some(body), { try $0.card(id)?.body }) { self?.follow(body) }
            } catch where !Task.isCancelled { workspace.fail(error) } catch {}
        }
        #if os(iOS)
        flushToken = workspace.services.addBackgroundFlush {
            do { try await autosave.flush() } catch { workspace.fail(error) }
        }
        #endif
    }

    /// 编辑器里显示的样子：只有标题的任务，标题后面留一行空的接着写。
    private static func shown(_ body: String, titled: Bool) -> String {
        guard titled else { return body }
        let (title, rest) = CueLines.split(body)
        return rest == nil ? title + "\n" : body
    }

    /// 编辑器一打开写着的字：上次没能存下的在就接着它。盖层飞来时屏外先按它画一帧（`CardFlight`）。
    static func opening(_ card: Card, titled: Bool = false, in workspace: Workspace) -> String {
        workspace.unsavedBodies[card.id]?.text ?? shown(card.body, titled: titled)
    }

    isolated deinit { stop() }

    private func stop() {
        watching?.cancel()
        #if os(iOS)
        if let flushToken { workspace.services.removeBackgroundFlush(flushToken) }
        flushToken = nil
        #endif
    }

    /// 这条现在叫什么：跟着正在写的字走，不等落盘。
    var title: String { CardText.label(of: text) }

    func changed(_ next: String) {
        text = next
        autosave.changed()
    }

    private func follow(_ body: String) {
        guard body != base else { return }
        autosave.changed()
        workspace.attempt { [autosave] in try await autosave?.flush() }
    }

    /// 等库回话时他又打了字、或输入法还没上屏，就不动编辑器：那几个字随后自己再来一趟，照样从 `base` 合起。
    private func settle() async throws {
        let shown = text, sent = shown == Self.shown(base, titled: titled) ? base : shown
        let saved = try await workspace.services.store.saveBody(sent, of: cardID, from: base)
        base = sent
        if saved.parted { workspace.say("两边改了同一处，留了两个版本", tone: .needsYou(.conflict), next: .go(.conflicts)) }
        guard saved.body != sent, text == shown, !handle.composing else { return }
        base = saved.body
        text = Self.shown(base, titled: titled)
        handle.replace(text)
    }

    func flushed() async throws -> Card? {
        try await autosave.flush()
        return try await workspace.services.store.card(cardID)
    }

    func leave() {
        stop()
        workspace.leaveEditing(cardID, flush: autosave) { UnsavedBody(text: self.text, base: self.base) }
    }
}

enum SaveState: Equatable {
    case idle, saving, saved, failed

    private static let savedDisplay: Duration = .seconds(1.5)

    static func linger(awaitsMac: Bool = false) async -> Bool {
        try? await Task.sleep(for: savedDisplay * (awaitsMac ? 2 : 1))
        return !Task.isCancelled
    }

    var text: String? {
        switch self {
        case .idle: nil
        case .saving: String(localized: "保存中…")
        case .saved: String(localized: "已保存")
        case .failed: String(localized: "保存失败")
        }
    }
}
