import CueEditor
import CueStore
import SwiftUI

struct Thumbnail: View {
    let hash: String
    var height: CGFloat
    var cornerRadius: CGFloat = Radius.block
    var fitWidth: CGFloat?
    var framed = true
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?

    static func pixels(height: CGFloat, scale: CGFloat) -> Int { Int(height * 3 * scale) }

    private var pixels: Int { Self.pixels(height: height, scale: scale) }

    var body: some View {
        let thumb = services.thumbs[hash]
        let sharp = image ?? Thumbnails.cached(at: services.store.files.directory.appending(path: hash), maxPixel: pixels)
        let aspect = thumb?.aspect ?? sharp.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) }
        Rectangle()
            .fill(palette.fill)
            .overlay {
                Sharpening(thumb: thumb?.image, sharp: sharp, aspect: aspect, mode: fitWidth == nil ? .fill : .fit)
                    .overlay { if aspect != nil { palette.mediaDim } }
                    // 铺满时裁掉的那截还接着指针（裁切只管画）：宽图会盖住旁边的格子，悬停亮错、点了没反应
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: width(aspect) ?? .infinity)
            .frame(height: height)
            .clipShape(framed ? AnyShape(.rect(cornerRadius: cornerRadius)) : AnyShape(.rect))
            .overlay { if framed { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(palette.hair) } }
            .picture(of: hash, pixels: pixels, covered: covered(by: thumb), into: $image)
    }

    private func covered(by thumb: Thumbs.Drawn?) -> Bool {
        guard let thumb else { return false }
        let side = Int(height * scale)
        return Thumb.covers(LookBox(width: fitWidth.map { Int($0 * scale) } ?? side, height: side, fills: fitWidth == nil).longestSide(of: thumb.size))
    }

    private func width(_ aspect: CGFloat?) -> CGFloat? { fitWidth.map { min($0, height * (aspect ?? 1)) } }
}
