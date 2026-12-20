import CueStore
import CueText
import SwiftUI

/// 整页编辑与任务气泡（标题是首段、同一个编辑器写，`titled`）共用这一份，各自只管怎么摆。编辑器是这段正文的唯一写者。
/// 手机进入后台时由壳层等它落盘（之后 App 可能被系统结束，离开页面的 onDisappear 不会再来）。
@Observable
final class CardEditing {
    let cardID: UUID
    let initialText: String
    @ObservationIgnored let handle = Handle()
    private(set) var text: String
    @ObservationIgnored let workspace: Workspace
    @ObservationIgnored private var autosave: Autosave?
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
        let unsaved = workspace.unsavedBodies[card.id]
        if let found = unsaved, let base = found.base, card.body != base {
            workspace.say(Dotted(String(localized: "这条在别处改过，没能保存的字接在了后面")), tone: .failure)
        }
        initialText = Self.initialText(card, titled: titled, unsaved: unsaved)
        text = initialText
        self.workspace = workspace
        let store = workspace.services.store, id = card.id
        let autosave = Autosave(
            save: { text in
                try await store.updateCard(id) { $0.body = text }
                workspace.unsavedBodies[id] = nil
            },
            onError: { workspace.fail($0) })
        self.autosave = autosave
        if unsaved != nil { autosave.changed(initialText) }
        #if os(iOS)
        flushToken = workspace.services.addBackgroundFlush {
            do { try await autosave.flush() } catch { workspace.fail(error) }
        }
        #endif
    }

    /// 编辑器一打开写着的字：没能保存的那段在就接着它（卡在别处改过就接在后面），否则是卡上的正文。盖层飞来时屏外先按它画一帧（`CardFlight`）。
    static func initialText(_ card: Card, titled: Bool = false, unsaved: UnsavedBody?) -> String {
        if let unsaved {
            guard let base = unsaved.base, card.body != base else { return unsaved.text }
            return [card.body, unsaved.text].joined(separator: "\n\n")
        }
        return titled && card.rest == nil ? CueLines.split(card.body).title + "\n" : card.body
    }

    #if os(iOS)
    isolated deinit {
        if let flushToken { workspace.services.removeBackgroundFlush(flushToken) }
    }
    #endif

    /// 这条现在叫什么：跟着正在写的字走，不等落盘。
    var title: String { CardText.label(of: text) }

    func changed(_ next: String) {
        text = next
        autosave?.changed(next)
    }

    func flushed() async throws -> Card? {
        try await autosave?.flush()
        return try await workspace.services.store.card(cardID)
    }

    func leave() {
        workspace.leaveEditing(cardID, flush: autosave, heading: CueSummary.title(of: initialText))
        #if os(iOS)
        if let flushToken { workspace.services.removeBackgroundFlush(flushToken) }
        flushToken = nil
        #endif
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
        case .failed: String(localized: "没能保存")
        }
    }
}
