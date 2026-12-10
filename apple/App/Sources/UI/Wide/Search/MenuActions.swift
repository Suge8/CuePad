#if os(macOS)
import AppKit

/// ⌘K 里的"动作"：主菜单此刻点得动的项，菜单是唯一来源，新加的菜单项不用另登记。按标题找，回车照菜单项执行。
struct MenuAction: Identifiable, Equatable {
    let item: NSMenuItem
    let title: String
    /// 从顶层菜单到它的上一层（"文件"、"显示"），找重名的项时分得开
    let path: [String]

    var id: ObjectIdentifier { ObjectIdentifier(item) }
    var shortcut: String? { Self.shortcut(item) }

    static func matching(_ text: String) -> [MenuAction] {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, let menu = NSApp.mainMenu else { return [] }
        return collect(menu, path: []).filter { action in words.allSatisfy { action.title.localizedStandardContains($0) } }
    }

    /// 先叫菜单按此刻的状态把各项验一遍（`update`）：点开菜单时系统也是这样定哪项灰掉；应用菜单的标题是 App 名，不算在路径里。
    private static func collect(_ menu: NSMenu, path: [String]) -> [MenuAction] {
        menu.update()
        return menu.items.flatMap { item -> [MenuAction] in
            if let submenu = item.submenu {
                let top = menu == NSApp.mainMenu && menu.index(of: item) == 0
                return collect(submenu, path: top ? path : path + [item.title])
            }
            guard !item.isSeparatorItem, !item.isHidden, !item.isAlternate, item.isEnabled, item.action != nil, !item.title.isEmpty else { return [] }
            return [MenuAction(item: item, title: item.title, path: path)]
        }
    }

    func perform() {
        guard let menu = item.menu else { return }
        menu.performActionForItem(at: menu.index(of: item))
    }

    private static func shortcut(_ item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return nil }
        let mask = item.keyEquivalentModifierMask
        var shown = ""
        if mask.contains(.control) { shown += "⌃" }
        if mask.contains(.option) { shown += "⌥" }
        if mask.contains(.shift) || key != key.lowercased() { shown += "⇧" }
        if mask.contains(.command) { shown += "⌘" }
        return shown + (keys[key] ?? key.uppercased())
    }

    private static let keys: [String: String] = [
        "\r": "↩", "\u{1b}": "esc", "\t": "⇥", " ": "Space", "\u{8}": "⌫", "\u{7f}": "⌫",
        String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑", String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
        String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←", String(UnicodeScalar(NSRightArrowFunctionKey)!): "→",
    ]
}
#endif
