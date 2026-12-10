nonisolated enum MessageMenu {
    enum Kind: Equatable, Sendable {
        case reply, mine
        case outgoing(failed: Bool)
        case cue
    }

    enum Item: Hashable, Sendable {
        case copy, selectText, annotate, share, saveAsIdea, editAgain, resend, remove
    }

    static func sections(for kind: Kind) -> [[Item]] {
        switch kind {
        case .reply:
            #if os(iOS)
            [[.copy, .selectText, .annotate, .share], [.saveAsIdea]]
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
        }
    }
}

extension MessageMenu.Item {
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
        case .annotate: .said
        case .share: .share
        case .saveAsIdea: .saveAsIdea
        case .editAgain: .write
        case .resend: .retry
        case .remove: .remove
        }
    }
}
