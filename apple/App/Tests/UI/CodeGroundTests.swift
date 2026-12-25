#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import CuePad

/// Mac 上代码块底下那一块照另排的一份字摆（`CodeGrounds`）：两份要折在同样的地方，不然前面的字差一行，底就错开一行。
/// `Text` 有两套折行，下面这两段在其中几种宽度下正好折得不一样多；离屏出图（`ImageRenderer`）走的不是屏上那一套，所以放进窗口里看。
@MainActor struct CodeGroundTests {
    private static let prose = """
    - 浮层与面板里的空白处不接点击，收起只有点外面与 Esc：在里面找东西时会点到空白，一点就收是误触。

    - 不带框的按钮（`PressStyle`），悬停底比字四周宽出一圈，不伸出所在面板的圆角：贴着字像把字框住，被圆角裁掉像画坏了。
    """
    private static let code = "```\n██\n\n██\n```"

    @Test func 代码块的底总正好垫在代码底下() throws {
        let window = NSWindow(contentRect: NSRect(x: -9000, y: 0, width: 900, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let alone = try margins(Self.code, width: 400, in: window)
        #expect(alone.count == 1)
        for width in stride(from: 260, through: 780, by: 13) {
            let found = try margins([Self.prose, Self.code, Self.prose, Self.code].joined(separator: "\n\n"), width: CGFloat(width), in: window)
            #expect(found == alone + alone, "宽 \(width)")
        }
    }

    /// 每块底：头一个实心字离它的上沿、最后一个离它的下沿各几个像素。
    private func margins(_ source: String, width: CGFloat, in window: NSWindow) throws -> [[Int]] {
        let inset: CGFloat = 16
        let view = NSHostingView(
            rootView: MarkdownText(source: source).frame(width: width, alignment: .leading).padding(inset).background(.white).environment(\.colorScheme, .light))
        window.contentView = view
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = CGFloat(image.pixelsHigh) / view.bounds.height
        func gray(_ x: CGFloat, _ y: Int) -> CGFloat { image.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.genericGray)?.whiteComponent ?? 1 }
        // 字左边那一圈只有底：连着几行有颜色就是一块
        let grounds = (0..<image.pixelsHigh).filter { gray(inset - Spacing.item / 2, $0) < 0.98 }
            .reduce(into: [Range<Int>]()) { blocks, y in
                if blocks.last?.upperBound == y { blocks[blocks.count - 1] = blocks[blocks.count - 1].lowerBound..<y + 1 } else { blocks.append(y..<y + 1) }
            }
        return try grounds.map { ground in
            let ink = ground.filter { gray(inset + 3, $0) < 0.4 }
            return [try #require(ink.first) - ground.lowerBound, ground.upperBound - 1 - (try #require(ink.last))]
        }
    }
}
#endif
