import CueStore

/// 一件东西能对它做什么：长按、右键、左滑「更多」、编辑页的省略号，三端都读这一份。
/// 进菜单的只有对这一件动手、而且这一屏上没有别处一下点得到的；去看的（任务写了什么、作品、进展）放在点进去的那一页。
/// 能点哪几样只看它此刻在哪（`Workspace.place`），排在哪一组由这一样自己说（`Item.group`），调用处两样都改不了，只能给灵感多带一样（编辑页的复制、Mac 墙上的选择）。
/// 在动的（进行中、等你）只能换地方；停着的（待办、做完的、灵感）才能归档、删掉。每一样点错了都能撤，撤不回来的只在回收站里。
nonisolated enum CardMenu {
    enum Place: Hashable, Sendable {
        case waiting(later: Bool)
        case advancing, todo, done, archived
        case idea, folder

        init(_ card: Card) {
            self = if card.archivedAt != nil { .archived } else {
                switch card.status {
                case .inProgress: .advancing
                case .todo: .todo
                case .done: .done
                case nil: card.isFolder ? .folder : .idea
                }
            }
        }
    }

    enum Group: CaseIterable, Sendable { case place, edit, remove }

    enum Item: Hashable, Sendable {
        case later, ready, complete, reopen, toTodo
        case pin, unpin, rename, move, copy, select
        case archive, unarchive, trash
        case indent, outdent, more

        var group: Group {
            switch self {
            case .later, .ready, .complete, .reopen, .toTodo: .place
            case .pin, .unpin, .rename, .move, .copy, .select, .indent, .outdent, .more: .edit
            case .archive, .unarchive, .trash: .remove
            }
        }
    }

    struct Swipes: Equatable, Sendable {
        var leading: [Item]
        var trailing: [Item]
    }

    static func swipes(for card: Card, indent: Bool) -> Swipes {
        if card.archivedAt != nil { return Swipes(leading: [.unarchive], trailing: [.trash]) }
        guard card.isTask else { return Swipes(leading: [], trailing: [.trash]) }
        return Swipes(leading: indent ? [.indent] : [], trailing: [.trash, .more])
    }

    static func sections(for card: Card, at place: Place, adding extra: Item? = nil) -> [[Item]] {
        let pin: Item = card.isPinned ? .unpin : .pin, isTop = card.parentID == nil
        let items: [Item] = switch place {
        case .waiting(let later): [later ? .ready : .later, .complete, .toTodo]
        case .advancing: [.complete] + (isTop ? [.toTodo, pin] : [])
        case .todo: [.complete, .archive, .trash]
        case .done: [.reopen, .archive, .trash]
        case .archived: [.unarchive, .trash]
        case .idea: [pin, .move, extra, .archive, .trash].compactMap(\.self)
        case .folder: [pin, .rename, .move, .archive, .trash]
        }
        return Group.allCases.map { group in items.filter { $0.group == group } }.filter { !$0.isEmpty }
    }
}
