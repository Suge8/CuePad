import CoreGraphics
import Foundation
import ImageIO

public enum ImageSize {
    /// 按图片自带的 DPI 折成点（截图 144dpi → 像素的一半）。
    public static func points(of source: CGImageSource) -> CGSize? {
        header(source).map { shown(CGSize(width: $0.pixels.width * 72 / $0.dpi.width, height: $0.pixels.height * 72 / $0.dpi.height), $0.turned) }
    }

    public static func pixels(of source: CGImageSource) -> CGSize? { header(source).map { shown($0.pixels, $0.turned) } }

    private static func shown(_ size: CGSize, _ turned: Bool) -> CGSize { turned ? CGSize(width: size.height, height: size.width) : size }

    private static func header(_ source: CGImageSource) -> (pixels: CGSize, dpi: CGSize, turned: Bool)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        func positive(_ key: CFString) -> Double? { (props[key] as? NSNumber).map(\.doubleValue).flatMap { $0 > 0 ? $0 : nil } }
        guard let width = positive(kCGImagePropertyPixelWidth), let height = positive(kCGImagePropertyPixelHeight) else { return nil }
        return (
            CGSize(width: width, height: height), CGSize(width: positive(kCGImagePropertyDPIWidth) ?? 72, height: positive(kCGImagePropertyDPIHeight) ?? 72),
            (5...8).contains(positive(kCGImagePropertyOrientation) ?? 1)
        )
    }
}
