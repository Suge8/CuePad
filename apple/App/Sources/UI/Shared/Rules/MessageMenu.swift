import Foundation

nonisolated enum MessageMenu {
    enum Kind: Equatable, Sendable {
        case reply, mine
        case outgoing(failed: Bool)
        case unconfirmed
        case cue
    }

    enum Item: Hashable, Sendable {
        case copy, selectText, annotate, share, saveAsIdea, editAgain, resend, remove
    }

    static func sections(for kind: Kind) -> [[Item]] {
        switch kind {
        case .reply:
            #if os(iOS)
            [[.copy, .annotate, .share], [.saveAsIdea]]
            #else
            [[.copy, .share], [.saveAsIdea]]
            #endif
        case .mine: [[.copy, .editAgain]]
        case .cue:
            #if os(iOS)
            [[.copy, .selectText, .share]]
            #else
            [[.copy, .share]]
            #endif
        case .outgoing(let failed): [failed ? [.copy, .resend] : [.copy], [.remove]]
        case .unconfirmed: [[.copy]]
        }
    }
}

nonisolated extension MessageMenu.Item {
    /// 一排里旁边写着字的：没有公认的图形
    var worded: Bool { self == .annotate }
}

extension MessageMenu.Item {
    /// 画成钮时的名字（读屏与指针停着的提示）：英文是句式，菜单里的（`title`）是标题式
    var name: LocalizedStringResource {
        switch self {
        case .copy: "复制"
        case .selectText: "选择文本"
        case .annotate: "批注"
        case .share: "分享"
        case .saveAsIdea: "存为灵感"
        case .editAgain: "编辑后重发"
        case .resend: "重发"
        case .remove: "移除"
        }
    }

    var title: String {
        switch self {
        case .copy: String(localized: "复制", table: "Menu")
        case .selectText: String(localized: "选择文本", table: "Menu")
        case .annotate: String(localized: "批注", table: "Menu")
        case .share: String(localized: "分享", table: "Menu")
        case .saveAsIdea: String(localized: "存为灵感", table: "Menu")
        case .editAgain: String(localized: "编辑后重发", table: "Menu")
        case .resend: String(localized: "重发", table: "Menu")
        case .remove: String(localized: "移除", table: "Menu")
        }
    }

    var icon: Icon {
        switch self {
        case .copy: .copy
        case .selectText: .selectText
        case .annotate: .annotate
        case .share: .share
        case .saveAsIdea: .idea
        case .editAgain: .write
        case .resend: .retry
        case .remove: .remove
        }
    }
}
