#if os(macOS)
import AppKit

/// Mac 测试摆窗口只此一种，没有标题栏：自己拼一扇带标题栏的，系统会给内容顶上垫一条带硬边的底，正式窗口（`WindowFactory`）没有，看着像产品改了样子。
final class TestWindow: NSWindow {
    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false  // 默认关窗时 AppKit 自己再释放一次，与 ARC 重复：测试进程随后在自动释放池里崩掉
    }

    override var canBecomeKey: Bool { true }
}
#endif
