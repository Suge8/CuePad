#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import CuePad

/// 自己画字的 `Text`（`TextRenderer`）整个画进一张贴图，高过 16384 像素就一个字都没有：看着它一段段出来的长回答不能整串交给它画。
/// 只有窗口服务器合成出来的画面看得出（视图自己画的位图里有字），所以拍这扇窗。
@MainActor struct LongReplyTests {
    @Test(.timeLimit(.minutes(1))) func 看着它出来的很长回答_出字时与说完后都有字() async throws {
        let source = "```\n" + (1...900).map { "port\($0): \(8000 + $0)" }.joined(separator: "\n") + "\n```"
        let opened = try await ink(of: MarkdownText(source: source), at: .bottom, for: .seconds(1)).last ?? 0
        #expect(opened > 0.005, "直接打开的那条")
        let ledgers = [RevealLedger(), RevealLedger()]
        // 打开对话的头一秒里排出来的不出字
        try await Task.sleep(for: .seconds(1.2))
        let watched = MarkdownText(source: source, reveal: .newest)
        let start = try await ink(of: watched.environment(\.revealLedger, ledgers[0]), at: .top, for: .seconds(4))
        let first = try #require(start.firstIndex { $0 > opened / 2 })
        #expect(start[first...].min()! > opened / 3, "出字途中，前面已经出来的")
        let end = try await ink(of: watched.environment(\.revealLedger, ledgers[1]), at: .bottom, for: .seconds(4))
        #expect(end.last! > opened * 0.9, "说完之后，停在末尾")
    }

    /// 一屏里停在一头看着它：每帧有字的地方占几成。
    private func ink(of reply: some View, at edge: UnitPoint, for time: Duration) async throws -> [Double] {
        let window = TestWindow(size: CGSize(width: 760, height: 600))
        window.contentView = NSHostingView(
            rootView: ScrollView { reply.frame(maxWidth: .infinity, alignment: .leading).padding(24) }.defaultScrollAnchor(edge).background(.white).environment(\.colorScheme, .light))
        window.orderBack(nil)
        defer { window.close() }
        var frames: [Double] = []
        let end = ContinuousClock.now + time
        while ContinuousClock.now < end {
            await NextFrame.wait()
            frames.append(try ink(on: window))
        }
        return frames
    }

    private func ink(on window: NSWindow) throws -> Double {
        // 拍自己的窗不要录屏权限；新接口（ScreenCaptureKit）拍自己的也要，旧的这个从 macOS 15 的 SDK 里拿掉了，系统里还在
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let image = try #require(unsafeBitCast(symbol, to: Capture.self)(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(window.windowNumber), CGWindowImageOption.boundsIgnoreFraming.rawValue)).takeRetainedValue()
        let width = image.width / 2, height = image.height / 2
        var pixels = [UInt8](repeating: 255, count: width * height)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Double(pixels.withUnsafeBufferPointer { $0.reduce(0) { $0 + ($1 < 160 ? 1 : 0) } }) / Double(pixels.count)
    }
}
#endif
