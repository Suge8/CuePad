import CueEditor
import CueText
import SwiftUI

extension Composer {
    var plus: some View {
        let cards = accepts.contains(.cards) ? [ChoiceMenu.Choice(title: LocalizedStringResource("灵感或任务", table: "Menu"), image: .icon(.pickCards)) { source = .cards }] : []
        let files = accepts.contains(.files) ? ComposerSource.fileChoices.map { choice in
            ChoiceMenu.Choice(title: choice.title, image: .icon(choice.icon)) { source = choice.source }
        } : []
        return MenuButton(sections: lead == nil ? [ChoiceMenu.Section(choices: cards + files)] : [], primary: lead?.act, press: .button,
                          accessibilityLabel: lead?.label ?? "添加") {
            PlusGlyph(icon: lead?.icon ?? .add, on: lead?.on == true, enabled: lead?.enabled != false)
                .animation(Motion.fade, value: lead)
        }
        .disabled(lead?.enabled == false)
        .fixedSize()
        .frame(width: ComposerMetrics.slot, height: buttonHeight)
    }

    func chip(_ outbox: Outbox) -> some View {
        let card = CardText(outbox.content), name = card.title.nonEmpty ?? String(localized: "附件")
        let attached = CueFormat.attachmentKeys(in: outbox.content).count
        let removable = outbox.card != keeps
        let shape = Radius.nested
        let menu = removable ? [ChoiceMenu.Section(choices: [
            ChoiceMenu.Choice(title: LocalizedStringResource("展开编辑", table: "Menu"), image: .icon(.expandEdit)) { expand(outbox) },
            ChoiceMenu.Choice(title: LocalizedStringResource("移除", table: "Menu"), image: .icon(.remove), destructive: true) { drop(outbox) },
        ])] : []
        return AttachmentButton(label: "附带：\(name)", menu: menu, open: { previewing = outbox }) {
            HStack(spacing: Spacing.item) {
                Image(.pickCards).foregroundStyle(palette.ink3)
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    Text(name).font(Typography.secondaryBold).foregroundStyle(palette.ink).lineLimit(1)
                    if accepts.contains(.files), attached > 0 {
                        Text("\(attached) 个附件").font(Typography.caption).foregroundStyle(palette.ink3)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, removable ? Spacing.group : Spacing.tight).padding(.trailing, removable ? Self.chipHeight : 0)
            .frame(minHeight: removable ? Self.chipHeight : nil)
            .pressFace(shape)
        }
        .overlay(alignment: .trailing) {
            if removable {
                Button { drop(outbox) } label: {
                    Label("移除", icon: .remove).labelStyle(.iconOnly).foregroundStyle(palette.ink2)
                        .frame(width: ComposerMetrics.glyphTarget, height: ComposerMetrics.glyphTarget).pressFace(.circle)
                }
                .buttonStyle(PressStyle(.button))
                .padding(.trailing, (Self.chipHeight - ComposerMetrics.glyphTarget) / 2)
            }
        }
        .background(removable ? palette.fill : .clear, in: shape)
    }

    var fileStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.item) {
                ForEach(draft.files) { file in
                    ZStack(alignment: .topTrailing) {
                        if file.isPictured {
                            ImageTile(key: file.key, among: draft.files, group: "draft")
                        } else {
                            FileChip(key: file.key, name: file.name, height: Self.stripSide, cornerRadius: ComposerMetrics.tileRadius,
                                     trailing: Self.removeSide + 2 * Spacing.tight, among: draft.files, group: "draft").frame(maxWidth: 220)
                        }
                        Button { draft.files.removeAll { $0 == file } } label: {
                            Image(.remove).font(Glyph.mark).foregroundStyle(palette.onMedia)
                                .frame(width: Self.removeSide, height: Self.removeSide)
                                .background(palette.mediaScrim, in: .circle)
                                .padding([.top, .trailing], Spacing.tight)
                                .frame(width: 44, height: 44, alignment: .topTrailing)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(file.kind == .image ? "移除这张图片" : "移除这个文件")
                    }
                    .modifier(AttachmentPop())
                }
                ForEach(draft.importing, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: ComposerMetrics.tileRadius).fill(palette.fill)
                        .overlay { Spinner(.small) }
                        .frame(width: Self.stripSide, height: Self.stripSide)
                        .accessibilityLabel("正在添加")
                        .modifier(AttachmentPop())
                }
            }
        }
    }

    static var stripSide: CGFloat { 64 }
    static var chipHeight: CGFloat { 44 }
    private static var removeSide: CGFloat { 20 }

    func add(_ incoming: [IncomingFile]) { workspace.importFiles(incoming, into: $draft) }

    func drop(_ outbox: Outbox) { draft.attachments.removeAll { $0.id == outbox.id } }

    func expand(_ outbox: Outbox) {
        draft.append(stored: outbox.content)
        drop(outbox)
        previewing = nil
        focus.wrappedValue = true
    }
}

private struct AttachmentPop: ViewModifier {

    func body(content: Content) -> some View {
        content.transition(Motion.pop)
    }
}

struct CardPanels<Picker: View, Preview: View>: ViewModifier {
    let on: Bool
    let picking: Binding<Bool>
    let previewing: Binding<Outbox?>
    @ViewBuilder let picker: () -> Picker
    @ViewBuilder let preview: (Outbox) -> Preview

    func body(content: Content) -> some View {
        if on {
            content
                .panel(isPresented: picking, content: picker)
                .panel(item: previewing, content: preview)
        } else {
            content
        }
    }
}
