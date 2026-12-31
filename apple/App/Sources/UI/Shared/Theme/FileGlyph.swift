import CueStore
import SwiftUI

/// 文件夹与文件的细颗粒小图标（`FolderGrain`）：文件夹是蓝的，纸是灰的，纸上画着是哪一类。颜色留给状态，不按类上色。
struct FileGlyph: View {
    /// 着色器里认的是这几个数
    enum Art: Int32, CaseIterable {
        case folder, opened, text, code, data, script, image, media, pdf
        /// 睡着的 Mac
        case asleep
        /// 另开的目录：文件夹上画着分叉
        case fork, forkOpened
    }

    let art: Art
    var side = Self.row
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale

    static let row: CGFloat = 20

    init(_ art: Art, side: CGFloat = Self.row) { (self.art, self.side) = (art, side) }

    var body: some View {
        let job = Self.job(art, side: side, scale: scale, palette)
        ZStack { if let image = FolderGrain.glyphs[job] { Image(decorative: image, scale: scale) } }
            .frame(width: side, height: side)
            // 换一份就换一个视图去要，不用 onChange：一帧里接连变几次时系统会漏掉后面的通知
            .background { Color.clear.onAppear { FolderGrain.glyphs.want(job) }.id(job) }
            .debugSettling(FolderGrain.glyphs[job] == nil)
            .readerHidden(true)
    }

    /// 一列里用得到的都先画好：树一出来就带着图标
    static func ready(scale: CGFloat, _ palette: Palette) async {
        let drawing = Art.allCases.map { FolderGrain.glyphs.want(job($0, side: row, scale: scale, palette)) }
        for task in drawing { await task.value }
    }

    private static func job(_ art: Art, side: CGFloat, scale: CGFloat, _ palette: Palette) -> FolderGrain.Glyph {
        FolderGrain.Glyph(
            art: art, side: Int((side * scale).rounded()), cell: Int(GrainGPU.pixels(scale)),
            ramp: GrainGPU.ramp(palette.grain([.folder, .opened, .fork, .forkOpened].contains(art) ? .moving : .quiet)), dark: palette.dark)
    }
}

#if os(iOS)
extension FileGlyph {
    init(file name: String, side: CGFloat = Self.row) { self.init(Self.art(of: name), side: side) }

    private static func art(of name: String) -> Art {
        switch PreviewKind(fileName: name) {
        case .image: .image
        case .video, .audio: .media
        case .pdf: .pdf
        default:
            switch (name as NSString).pathExtension.lowercased() {
            case "json", "yml", "yaml", "toml", "plist", "xcstrings", "xcconfig", "ckdb", "csv", "sql": .data
            case "sh", "zsh", "bash", "fish": .script
            case let suffix where !["md", "txt", ""].contains(suffix) && CodeInk(name) != nil: .code
            default: .text
            }
        }
    }
}
#endif
