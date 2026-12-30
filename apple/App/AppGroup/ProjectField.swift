import CoreGraphics
import SwiftUI

/// 项目的颜色铺成的一片：形状是一格一个字节的浓淡（0 是空的，1 到 255 由淡到浓），颜色从 `Palette.field` 查。
/// App 里由显卡现画（`GrainGPU.Field`），小组件里跑不了显卡，用烘好的那张浓淡（`widgetArtIfAsked`）。
enum ProjectField {
    static let asset = "project-field"

    static func image(_ tones: Data, width: Int, height: Int, ramp: [Color]) -> CGImage {
        var table: [UInt8] = [0, 0, 0]
        for level in 1...255 {
            let at = Double(level - 1) / 254 * Double(ramp.count - 1), step = min(Int(at), ramp.count - 2)
            let color = ramp[step].mix(with: ramp[step + 1], by: at - Double(step), in: .perceptual).resolve(in: EnvironmentValues())
            table += [color.red, color.green, color.blue].map { UInt8((min(max($0, 0), 1) * 255).rounded()) }
        }
        let colors = CGColorSpace(indexedBaseSpace: CGColorSpace(name: CGColorSpace.sRGB)!, last: 255, colorTable: table)!
        let whole = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: colors, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: CGDataProvider(data: tones as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return tones.contains(0) ? whole.copy(maskingColorComponents: [0, 0])! : whole
    }
}
