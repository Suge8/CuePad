import CueStore
import CueText
import Foundation
import ImageIO

/// 附件的小图（`Thumb`）：画到时当场从库里读出、解好（一张约 0.2 毫秒），格子的第一帧就有画面与比例。还没到的，到了以后画它的那几处自己重画。
@Observable final class Thumbs {
    final class Drawn {
        let image: CGImage
        let size: CGSize
        let milliseconds: Int?
        /// 方格里画的那一块（`DeliverableLooks.detailRegion`）
        private(set) lazy var detail = image.cropping(to: DeliverableLooks.detailRegion(image, aspect: 1)) ?? image

        var aspect: CGFloat { size.width / size.height }

        init(image: CGImage, size: CGSize, milliseconds: Int? = nil) { (self.image, self.size, self.milliseconds) = (image, size, milliseconds) }
    }

    @ObservationIgnored private let store: CueStore
    @ObservationIgnored private let drawn = {
        let cache = NSCache<NSString, Drawn>()
        cache.totalCostLimit = 32 << 20
        return cache
    }()
    /// 只有没读到的才看它：来了新的小图，那几处再读一次
    private(set) var latest: String?

    init(store: CueStore) { self.store = store }

    subscript(key: String) -> Drawn? {
        guard Thumb.suits(key), let hash = AttachmentKey.parts(key)?.hash else { return nil }
        if let known = drawn.object(forKey: hash as NSString) { return known }
        _ = latest
        guard let thumb = try? store.snapshot({ try $0.thumb(hash) }).value,
              let source = CGImageSourceCreateWithData(thumb.image as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        let new = Drawn(image: image, size: thumb.size, milliseconds: thumb.milliseconds)
        drawn.setObject(new, forKey: hash as NSString, cost: image.bytesPerRow * image.height)
        return new
    }

    func follow() async throws {
        for try await latest in store.observe({ try $0.latestThumb() }) { self.latest = latest }
    }
}
