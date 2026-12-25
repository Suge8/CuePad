import QuartzCore
import SwiftUI

extension LoopLayer.Host {
    /// 从左下淡着飞进来、停一下、往右上淡着飞走
    static func fly(_ plane: CALayer, side: CGFloat) {
        let period = 1.3, lands = 0.32, leaves = 0.62, distance = side * 0.6
        func along(_ t: Double) -> Double {
            if t < lands { return UnitCurve.easeOut.value(at: t / lands) - 1 }
            return t < leaves ? 0 : UnitCurve.easeIn.value(at: (t - leaves) / (1 - leaves))
        }
        loop("transform", every: period, on: plane) { NSValue(caTransform3D: CATransform3DMakeTranslation(along($0) * distance, -along($0) * distance, 0)) }
        loop("opacity", every: period, key: "fade", on: plane) { 1 - abs(along($0)) }
    }

    private static var planes: [PlaneKey: CGImage] = [:]

    private struct PlaneKey: Hashable {
        let side: CGFloat
        let scale: CGFloat
    }

    static func plane(side: CGFloat, scale: CGFloat) -> CGImage? {
        let key = PlaneKey(side: side, scale: scale)
        if let cached = planes[key] { return cached }
        let pixels = Int((side * scale).rounded())
        guard let symbol = Icon.send.platformImage, pixels > 0,
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        let point = side * 0.86
        #if os(iOS)
        guard let sized = symbol.applyingSymbolConfiguration(.init(pointSize: point, weight: .semibold)) else { return nil }
        UIGraphicsPushContext(context)
        // CGContext 的 y 朝上，UIKit 画图按 y 朝下
        context.translateBy(x: 0, y: side)
        context.scaleBy(x: 1, y: -1)
        sized.draw(in: CGRect(x: (side - sized.size.width) / 2, y: (side - sized.size.height) / 2, width: sized.size.width, height: sized.size.height))
        UIGraphicsPopContext()
        #else
        guard let sized = symbol.withSymbolConfiguration(.init(pointSize: point, weight: .semibold)) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        sized.draw(in: NSRect(x: (side - sized.size.width) / 2, y: (side - sized.size.height) / 2, width: sized.size.width, height: sized.size.height))
        NSGraphicsContext.restoreGraphicsState()
        #endif
        planes[key] = context.makeImage()
        return planes[key]
    }
}
