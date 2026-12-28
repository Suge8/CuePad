#if os(macOS) && DEBUG
import AppKit

/// 脚本起的实例的窗口待在哪：不进用户的桌面，待在自己建的一个桌面里，垫在壁纸底下。画面照常合成，按窗口截图录屏、后台点按、量性能都照常；用户切桌面、进全屏都到不了它，他的指针也碰不到。
/// `xc.sh` 编的包不进程序坞（LSUIElement）；用户正全屏时，系统把这种应用新开的窗口放到全屏应用上面那一层，排到所有窗口最后也还在他眼前
/// （实测 macOS 27.3，进程序坞的应用就落回普通桌面）。改窗口层级压到壁纸底下也不行：按层级认窗口的后台点按（bcu）找不到它，菜单照样冒到最前。
/// 每扇窗（弹层、菜单、系统面板也是）上屏前先归进来，AppKit 那一刻发 `_NSWindowWillBecomeVisible`；桌面的接口是 SkyLight 的，都没公开。桌面随进程收掉，被 KILL 也是。
/// 露面只看一件事：前台应用是不是本进程（`ui.py --front` 把它拉到前台）。是就把桌面升到与用户的同高，窗口照常排到最前、真实的指针点得到，不是就垫回去。再高一层也看得见、点得到，系统的拖放却接不上（实测 macOS 27.3）。
/// 给人看的（`-CuePadOnTop YES`）与要占前台的（`-CuePadForeground YES`，`DebugForeground`）是普通窗口，待在用户的桌面。
enum DebugDesktop {
    /// 从 Xcode 跑的进程序坞，窗口同正式版：那是人要看。
    static let isBackground = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true

    private static let hides = isBackground && !DebugScene.args.layoutOpts.onTop && !DebugScene.args.driveOpts.foreground
    private static let connection = CGSMainConnectionID()
    private static let desktop = CGSSpaceCreate(connection, 1, nil)
    private static var raised = false {
        didSet { CGSSpaceSetAbsoluteLevel(connection, desktop, raised ? 0 : -1) }
    }

    /// 要在第一扇窗上屏之前。
    static func open() {
        guard hides else { return }
        raised = false
        CGSShowSpaces(connection, [desktop] as CFArray)
        NotificationCenter.default.addObserver(forName: Notification.Name("_NSWindowWillBecomeVisible"), object: nil, queue: nil) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { CGSAddWindowsToSpaces(connection, [window.windowNumber] as CFArray, [desktop] as CFArray) }
        }
        keepPointerOut()
        onFront { raised = $0 }
    }

    /// 露面之前，谁问指针在哪都答在窗口外：SwiftUI 排版时按窗口报的指针位置算悬停，垫在壁纸底下的也算（实测 macOS 27.3），
    /// 他的鼠标停在哪，截图、测量里那一块就亮着。
    private static func keepPointerOut() {
        let asked = #selector(getter: NSWindow.mouseLocationOutsideOfEventStream)
        let method = class_getInstanceMethod(NSWindow.self, asked)!
        let real = unsafeBitCast(method_getImplementation(method), to: (@convention(c) (NSWindow, Selector) -> NSPoint).self)
        let ours: @convention(block) (NSWindow) -> NSPoint = { raised ? real($0, asked) : NSPoint(x: -10000, y: -10000) }
        method_setImplementation(method, imp_implementationWithBlock(ours))
    }

    /// 前台换了应用就报是不是换成了本进程。不看 `NSApp.isActive`：后台点按（bcu）会让本进程自以为激活了，前台其实没换。
    static func onFront(_ change: @escaping @MainActor (Bool) -> Void) {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let mine = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication == .current
            MainActor.assumeIsolated { change(mine) }
        }
    }

    /// 用户眼前是不是别的应用的全屏。公开的 `currentSystemPresentationOptions` 进程刚起来时认不出（实测 macOS 27.3）。
    static var userIsFullScreen: Bool { CGSSpaceGetType(connection, CGSGetActiveSpace(connection)) == 4 }

    /// 起来后查一次：哪版系统改了这套接口、窗口没垫到壁纸底下，就报错退出，不悄悄露在用户眼前。
    static func requireHidden(_ window: NSWindow) {
        guard hides, !raised else { return }
        let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(window.windowNumber)) as? [[CFString: Any]] ?? []
        guard !above.contains(where: { $0[kCGWindowLayer] as? Int32 ?? 0 <= CGWindowLevelForKey(.desktopWindow) }) else { return }
        DebugScene.abandon("窗口没藏住", DebugScene.Unmet("它没垫到壁纸底下，这版系统大概改了 DebugDesktop 用的接口"))
    }
}

@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> UInt32
/// 标志只能是 1，别的值访达会在这个桌面上画图标
@_silgen_name("CGSSpaceCreate") private func CGSSpaceCreate(_ connection: UInt32, _ flag: Int32, _ options: CFDictionary?) -> UInt64
@discardableResult
@_silgen_name("CGSSpaceSetAbsoluteLevel") private func CGSSpaceSetAbsoluteLevel(_ connection: UInt32, _ space: UInt64, _ level: Int32) -> Int32
@_silgen_name("CGSShowSpaces") private func CGSShowSpaces(_ connection: UInt32, _ spaces: CFArray)
@_silgen_name("CGSGetActiveSpace") private func CGSGetActiveSpace(_ connection: UInt32) -> UInt64
/// 0 是普通桌面，4 是全屏应用的
@_silgen_name("CGSSpaceGetType") private func CGSSpaceGetType(_ connection: UInt32, _ space: UInt64) -> Int32
@_silgen_name("CGSAddWindowsToSpaces") private func CGSAddWindowsToSpaces(_ connection: UInt32, _ windows: CFArray, _ spaces: CFArray)
#endif
