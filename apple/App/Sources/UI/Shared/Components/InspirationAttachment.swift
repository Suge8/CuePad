import CueEditor
import SwiftUI

struct InspirationImage: View {
    let key: String
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview
    @State private var image: CGImage?

    private static let pixels = Thumbnail.pixels(height: Spacing.reading, scale: 2)

    var body: some View {
        let thumb = services.thumbs[key]
        let sharp = image ?? Thumbnails.cached(at: services.store.files.directory.appending(path: key), maxPixel: Self.pixels)
        Button {
            workspace.openAttachment(DraftFile(key: key, name: ""), group: key, with: openPreview)
        } label: {
            if let aspect = thumb?.aspect ?? sharp.map({ CGFloat($0.width) / CGFloat(max($0.height, 1)) }) {
                Sharpening(thumb: thumb?.image, sharp: sharp, aspect: aspect, mode: .fit)
                    .overlay(alignment: .bottomLeading) { MediaMark(key: key, kind: .image).padding(Spacing.item) }
            } else {
                Label(FileStatus.line(name: key, file: nil, transfer: services.syncing.fileTransfers[key]).detail, icon: .attachment)
            }
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityLabel("查看图片")
        .picture(of: key, pixels: Self.pixels, covered: false, into: $image)
    }
}

struct InspirationFile: View {
    let file: DraftFile
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.openPreview) private var openPreview
    @State private var original: URL?

    var body: some View {
        let transfer = services.syncing.fileTransfers[file.key]
        Button { workspace.openAttachment(file, group: file.key, with: openPreview) } label: {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Label(file.name, icon: .attachment)
                if transfer != nil { Text(FileStatus.line(name: "", file: nil, transfer: transfer).detail).font(Typography.caption) }
            }
        }
        .buttonStyle(PressStyle())
        .font(Typography.secondary)
        .original(of: file.key, into: $original)
    }
}
