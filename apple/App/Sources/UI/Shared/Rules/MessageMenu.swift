import Foundation

nonisolated enum MessageMenu {
    enum Kind: Equatable, Sendable {
        case reply, mine
        case outgoing(failed: Bool)
        case unconfirmed
        case cue
    }

    enum Item: Hashable, Sendable {
        case copy, share, saveAsIdea, editAgain, resend, remove
    }

    static func sections(for kind: Kind) -> [[Item]] {
        switch kind {
        case .reply: [[.copy, .share], [.saveAsIdea]]
        case .mine: [[.copy, .editAgain]]
        case .cue: [[.copy, .share]]
        case .outgoing(let failed): [failed ? [.copy, .resend] : [.copy], [.remove]]
        case .unconfirmed: [[.copy]]
        }
    }
}

extension MessageMenu.Item {
    /// 画成钮时的名字（读屏与指针停着的提示）：英文是句式，菜单里的（`title`）是标题式
    var name: LocalizedStringResource {
        switch self {
        case .copy: "复制"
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
        case .share: .share
        case .saveAsIdea: .idea
        case .editAgain: .write
        case .resend: .retry
        case .remove: .remove
        }
    }
}
