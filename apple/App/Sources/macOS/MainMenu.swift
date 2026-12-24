#if os(macOS)
import AppKit
import WebKit

enum MainMenu {
    static func install() {
        let main = build()
        NSApp.mainMenu = main
        NSApp.windowsMenu = main.items.dropLast().last?.submenu
        NSApp.helpMenu = main.items.last?.submenu
    }

    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(title: "CuePad", items: [
            .item(LocalizedStringResource("关于 CuePad", table: "Menu"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .item(LocalizedStringResource("检查更新…", table: "Menu"), #selector(AppDelegate.checkForUpdates(_:)), ""),
            .separator,
            .item(LocalizedStringResource("设置…", table: "Menu"), #selector(AppDelegate.showSettings(_:)), ","),
            .separator,
            .item(LocalizedStringResource("隐藏 CuePad", table: "Menu"), #selector(NSApplication.hide(_:)), "h"),
            .separator,
            .item(LocalizedStringResource("退出 CuePad", table: "Menu"), #selector(NSApplication.terminate(_:)), "q"),
        ]))
        main.addItem(submenu(title: LocalizedStringResource("文件", table: "Menu"), items: [
            .item(LocalizedStringResource("添加灵感", table: "Menu"), #selector(AppDelegate.newCard(_:)), "n"),
            .item(LocalizedStringResource("新会话…", table: "Menu"), #selector(AppDelegate.newSession(_:)), "n", [.option, .command]),
            .separator,
            .item(LocalizedStringResource("和 Cue 通话", table: "Menu"), #selector(AppDelegate.toggleVoiceCall(_:)), ""),
        ]))
        main.addItem(submenu(title: LocalizedStringResource("编辑", table: "Menu"), items: [
            .item(LocalizedStringResource("撤销", table: "Menu"), Selector(("undo:")), "z"),
            .item(LocalizedStringResource("重做", table: "Menu"), Selector(("redo:")), "Z"),
            .separator,
            .item(LocalizedStringResource("剪切", table: "Menu"), #selector(NSText.cut(_:)), "x"),
            .item(LocalizedStringResource("拷贝", table: "Menu"), #selector(NSText.copy(_:)), "c"),
            .item(LocalizedStringResource("粘贴", table: "Menu"), #selector(NSText.paste(_:)), "v"),
            .item(LocalizedStringResource("全选", table: "Menu"), #selector(NSText.selectAll(_:)), "a"),
            .separator,
            // 系统的查找条（全屏页里的 PDF，`PDFFindHost`）：动作经响应链找接得住的，tag 是 `NSTextFinder.Action`
            .item(LocalizedStringResource("查找…", table: "Menu"), #selector(NSResponder.performTextFinderAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue),
            .item(LocalizedStringResource("查找下一个", table: "Menu"), #selector(NSResponder.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue),
            .item(LocalizedStringResource("查找上一个", table: "Menu"), #selector(NSResponder.performTextFinderAction(_:)), "G", tag: NSTextFinder.Action.previousMatch.rawValue),
        ]))
        main.addItem(submenu(title: LocalizedStringResource("显示", table: "Menu"), items: [
            .item(LocalizedStringResource("搜索", table: "Menu"), #selector(AppDelegate.toggleSearch(_:)), "k"),
            .item(LocalizedStringResource("进展", table: "Menu"), #selector(AppDelegate.showProgress(_:)), "T"),
            // 标题是项目名，没那么多项目的藏起（`AppDelegate.validateMenuItem`）
            .submenu(LocalizedStringResource("项目", table: "Menu"), (1...9).map { .item(LocalizedStringResource("项目 \($0)", table: "Menu"), #selector(AppDelegate.showProject(_:)), "\($0)", tag: $0) }),
            .separator,
            // 同 Safari、终端、Xcode 换标签的键
            .item(LocalizedStringResource("上一个会话", table: "Menu"), #selector(AppDelegate.previousSession(_:)), "{"),
            .item(LocalizedStringResource("下一个会话", table: "Menu"), #selector(AppDelegate.nextSession(_:)), "}"),
            .item(LocalizedStringResource("上一条你说的", table: "Menu"), #selector(AppDelegate.previousSaid(_:)), "\u{F700}", [.command, .option]),
            .item(LocalizedStringResource("回到最新", table: "Menu"), #selector(AppDelegate.latestSaid(_:)), "\u{F701}", [.command, .option]),
            // 同 Xcode 的"跳到下一个问题"
            .item(LocalizedStringResource("下一个等你的会话", table: "Menu"), #selector(AppDelegate.nextWaiting(_:)), "'"),
            .separator,
            // macOS 标准的显示/隐藏侧栏；不用 ⌘\：常见的 1Password 把它占作全局快捷键，按键到不了 App
            .item(LocalizedStringResource("侧栏", table: "Menu"), #selector(AppDelegate.toggleCueSidebar(_:)), "s", [.control, .command]),
            .item(LocalizedStringResource("右栏", table: "Menu"), #selector(AppDelegate.toggleCueColumn(_:)), "i", [.control, .command]),
            .item(LocalizedStringResource("切换栏焦点", table: "Menu"), #selector(MainShellWindow.switchWideFocus(_:)), "\t", [.control]),
            .item(LocalizedStringResource("会话移到左边", table: "Menu"), #selector(WideColumnView.moveWideLeft(_:)), "\u{F702}", [.command, .option]),
            .item(LocalizedStringResource("会话移到右边", table: "Menu"), #selector(WideColumnView.moveWideRight(_:)), "\u{F703}", [.command, .option]),
            .separator,
            // 活预览里的网页（同 Safari 的键）：经响应链交给有焦点的网页视图，它按能不能退、进自己停用；触控板双指左右滑也是这两下
            .item(LocalizedStringResource("后退", table: "Menu"), #selector(WKWebView.goBack(_:)), "["),
            .item(LocalizedStringResource("前进", table: "Menu"), #selector(WKWebView.goForward(_:)), "]"),
        ]))
        main.addItem(replyMenu())
        let window = submenu(title: LocalizedStringResource("窗口", table: "Menu"), items: [
            .item(LocalizedStringResource("关闭", table: "Menu"), #selector(NSWindow.performClose(_:)), "w"),
            .item(LocalizedStringResource("最小化", table: "Menu"), #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        main.addItem(window)
        main.addItem(submenu(title: LocalizedStringResource("帮助", table: "Menu"), items: [.item(LocalizedStringResource("反馈问题…", table: "Menu"), #selector(AppDelegate.sendFeedback(_:)), "")]))
        return main
    }

    private static func replyMenu() -> NSMenuItem {
        let menu = NSMenu(title: String(localized: "回复", table: "Menu"))
        for key in ReplyShortcut.allCases {
            let item = menu.addItem(withTitle: key.title, action: #selector(GrowingTextView.performReplyShortcut(_:)), keyEquivalent: key.input)
            item.keyEquivalentModifierMask = key.shift ? [.command, .shift] : .command
            item.tag = key.rawValue
        }
        menu.addItem(.separator())
        // 同终端、Xcode 停下在跑的那个键
        menu.addItem(withTitle: String(localized: "打断本轮", table: "Menu"), action: #selector(AppDelegate.interruptTurn(_:)), keyEquivalent: ".")
        let holder = NSMenuItem()
        holder.title = menu.title
        holder.submenu = menu
        return holder
    }

    private enum Entry {
        case item(LocalizedStringResource, Selector, String, NSEvent.ModifierFlags = .command, tag: Int = 0)
        case submenu(LocalizedStringResource, [Entry])
        case separator
    }

    private static func submenu(title: LocalizedStringResource, items: [Entry]) -> NSMenuItem {
        let menu = NSMenu(title: String(localized: title))
        for entry in items {
            switch entry {
            case let .item(title, action, key, modifiers, tag):
                let item = menu.addItem(withTitle: String(localized: title), action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                item.tag = tag
            case let .submenu(title, items): menu.addItem(submenu(title: title, items: items))
            case .separator: menu.addItem(.separator())
            }
        }
        let holder = NSMenuItem()
        holder.title = menu.title
        holder.submenu = menu
        return holder
    }
}
#endif
