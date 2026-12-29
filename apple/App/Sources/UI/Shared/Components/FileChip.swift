import CueEditor
import CueStore
import SwiftUI

/// 一份文件的样子：左边小图或图标，右边名字与一行说明，在传的底下一条进度。
struct FileFace<Picture: View>: View {
    let name: String
    let detail: String
    let progress: Double?
    var height: CGFloat = 56
    var cornerRadius = Radius.block
    var trailing = Spacing.item
    @ViewBuilder let picture: Picture
    @Environment(\.palette) private var palette

    var body: some View {
        let side = height - 2 * Spacing.item
        HStack(spacing: Spacing.item) {
            picture.frame(width: side, height: side)
            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(verbatim: name).font(Typography.secondaryBold).foregroundStyle(palette.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text(verbatim: detail).font(Typography.caption).foregroundStyle(palette.ink3).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, Spacing.item).padding(.trailing, trailing)
        .frame(height: height)
        .background(palette.fill, in: .rect(cornerRadius: cornerRadius))
        .overlay(alignment: .bottom) {
            if let progress {
                Capsule().fill(palette.hair)
                    .overlay { Capsule().fill(palette.ink2).scaleEffect(x: progress, anchor: .leading) }
                    .frame(height: 3)
                    .padding(.leading, side + Spacing.block).padding(.trailing, Spacing.group).padding(.bottom, Spacing.tight)
                    .animation(Motion.fade, value: progress)
            }
        }
        .contentShape(.rect)
    }
}

struct FileChip: View {
    let key: String
    let name: String
    var height: CGFloat = 56
    var cornerRadius = Radius.block
    var trailing = Spacing.item
    var among: [DraftFile] = []
    var group = "file"
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var file: URL?
    @State private var chip: CGImage?

    private var thumbSide: CGFloat { height - 2 * Spacing.item }
    private var thumbRadius: CGFloat { max(Radius.chip, cornerRadius - Spacing.item) }

    var body: some View {
        let status = FileStatus.line(name: name, file: file, key: key, services.syncing)
        Button(action: tap) {
            FileFace(name: name, detail: status.detail, progress: status.progress, height: height, cornerRadius: cornerRadius, trailing: trailing) { picture }
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityLabel(Dotted(name, status.detail).spoken)
        .accessibilityHint("打开")
        .original(of: key, into: $file)
        .task(id: file) {
            guard let file, services.thumbs[key] == nil else { return }
            chip = await Thumbnails.chip(at: file, side: thumbSide, scale: scale)
        }
    }

    private var picture: some View {
        Group {
            if let thumbnail = services.thumbs[key]?.image ?? chip {
                Image(decorative: thumbnail, scale: scale).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: thumbRadius))
            } else {
                Image(Icon.file(named: name)).font(Glyph.large).foregroundStyle(palette.ink3)
            }
        }
        .frame(width: thumbSide, height: thumbSide)
        .previewSource(PreviewZoomKey(group: group, preview: PreviewItem.id(of: key)), cornerRadius: thumbRadius) { [services, key] in
            await AttachmentLooks.picture(key, services)
        }
    }

    private func tap() {
        workspace.openAttachment(DraftFile(key: key, name: name), among: among, group: group, with: openPreview)
    }
}

struct ImageTile: View {
    let key: String
    var side: CGFloat = 64
    var among: [DraftFile] = []
    var group = "file"
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview
    @Environment(\.displayScale) private var scale

    private var kind: PreviewKind? { PreviewKind(fileName: key) }

    var body: some View {
        Button {
            workspace.openAttachment(DraftFile(key: key, name: ""), among: among, group: group, with: openPreview)
        } label: {
            Thumbnail(hash: key, height: side, cornerRadius: ComposerMetrics.tileRadius).frame(width: side)
                .previewSource(PreviewZoomKey(group: group, preview: PreviewItem.id(of: key)), cornerRadius: ComposerMetrics.tileRadius) { [services, key, side, scale] in
                    await AttachmentLooks.picture(key, pixels: Thumbnail.pixels(height: side, scale: scale), services)
                }
                .overlay(alignment: .bottomLeading) { if kind == .video { MediaMark(key: key, kind: kind, worded: true).padding(Spacing.tight) } }
                .pressFace(.rect(cornerRadius: ComposerMetrics.tileRadius))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(kind?.label ?? "")
    }
}
