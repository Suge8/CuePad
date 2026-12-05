import CueStore
import OSLog
import QuartzCore
import SwiftUI
import Synchronization

/// 头像各拍的全部贴图拼成的那一张（cue-rig，design/tools/cue-layers.py 出的；每层取一格，`CueRig`）：渲染服务里只有这一张纹理，同屏几只共用。
/// 启动时在后台解一次（`load`），主线程不解 PNG；解好之前头像就要画的话画 SwiftUI 的静止图（`CueAvatar`），与停稳的层一个样子，换过去看不出。
@Observable final class CueSheet {
    static let shared = CueSheet()

    var image: CGImage? {
        access(keyPath: \.image)
        return Self.decoded.withLock { $0?.image }
    }

    private struct Decoded: @unchecked Sendable {
        let image: CGImage
    }

    nonisolated private static let decoded = Mutex<Decoded?>(nil)
    nonisolated private static let name = "cue-rig"
    nonisolated private static let log = Logger(subsystem: AppIdentity.id, category: "cue-sheet")
    @ObservationIgnored private var loading = false

    private init() {}

    /// 启动时调一次，在后台解码（几毫秒）：不等首帧——首屏就有头像，等首帧再解的话头像第一次出现画的是静止图，由系统在主线程解。
    func load() {
        guard !loading else { return }
        loading = true
        let target = Self.displaySpace()
        Task.detached(priority: .userInitiated) {
            let image = Self.decode(into: target)
            Self.decoded.withLock { $0 = image.map(Decoded.init) }
            await MainActor.run { CueSheet.shared.withMutation(keyPath: \.image) {} }
        }
    }

    nonisolated private static func decode(into target: CGColorSpace?) -> CGImage? {
        let start = ContinuousClock.now
        #if os(iOS)
        let source = UIImage(named: name)?.cgImage
        #else
        let source = NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
        guard let source else {
            log.error("头像贴图缺了，只画静止图：\(name, privacy: .public)")
            return nil
        }
        guard let context = CGContext(
            data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: target ?? space(of: source),
            // BGRA 预乘是 Core Animation 直接收的格式：给 RGBA 的话交上去那一下主线程要整张转一遍
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        let image = context.makeImage()
        log.notice("头像贴图解好：\(source.width, privacy: .public)×\(source.height, privacy: .public)，\(ContinuousClock.now - start, privacy: .public)")
        return image
    }

    /// 贴图画进哪个色彩空间。Mac 是启动时主屏的空间（常是显示器自己的无名 ICC 配置）：Core Animation 按屏幕空间合成，贴图不是同一个空间对象时，
    /// 建层交上去那一下要在主线程整张转一遍（Time Profiler 里 `CA::Render::copy_image`），还在渲染服务里另存一份，所以在后台按色彩管理先转好，
    /// 看起来与静止图一样。只取这一次、不随窗口换屏重建：换到别的屏颜色照样对（Core Animation 自己转），只是之后建层的那一下回到主线程转一次。
    /// iOS 为 nil，沿用源图的 sRGB。
    private static func displaySpace() -> CGColorSpace? {
        #if os(macOS)
        NSScreen.main?.colorSpace?.cgColorSpace
        #else
        nil
        #endif
    }

    /// 没有屏幕空间时画进源图自己的色彩空间：一律画进设备 RGB 的话，P3 屏上层与静止图（`Image(still)`）有色差，解好换过去那一下看得出。
    nonisolated private static func space(of image: CGImage) -> CGColorSpace {
        image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }
}
