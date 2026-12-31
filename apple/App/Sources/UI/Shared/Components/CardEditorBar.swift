import CueEditor
import CueStore
import CueText
import SwiftUI

/// 自己滚动的正文编辑器左下角浮着的那一排：手机、iPad 上聚焦时的「+」，正文里有变量时的变量取值。左缘与正文的字对齐（正文按 `maxTextWidth` 居中时跟着居中）。
/// 随内容长高的编辑器（还没发出去的那件任务，`TaskLetter`）没有这一排：「+」在它的底栏，变量的取值行直接摆在正文下面。
struct CardEditorBar: View {
    let card: Card
    let editing: CardEditing
    let theme: CueEditorTheme

    var body: some View {
        GlassEffectContainer(spacing: Spacing.item) {
            HStack(spacing: Spacing.item) {
                #if os(iOS)
                if inserting {
                    CardInsertMenu(editing: editing) { FloatingGlyph(icon: .add) }
                        .transition(Motion.pop)
                }
                #endif
                VariablesChip(card: card, editing: editing)
                if card.conflictOf != nil { ConflictChip() }
                if card.deletedAt != nil { TrashedChip(card: card.id) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: theme.maxTextWidth.map { $0 + 2 * Self.bleed })
        .padding([.horizontal, .bottom], Self.margin(theme))
        .frame(maxWidth: .infinity)
        .animation(Motion.nudge, value: inserting)
    }

    private var inserting: Bool {
        #if os(iOS)
        editing.handle.focused
        #else
        false
        #endif
    }

    static func clearance(_ theme: CueEditorTheme) -> CGFloat { margin(theme) + FloatingGlyph.size + Spacing.item }

    private static func margin(_ theme: CueEditorTheme) -> CGFloat { theme.horizontalInset - bleed }
    private static var bleed: CGFloat { (FloatingGlyph.size - FloatingGlyph.face) / 2 }
}

/// 冲突副本（`Card.conflictOf`）：别处同时改了同一处，两份并排留着。点开两个版本选一份的那一页（`ConflictsScreen`）。
private struct ConflictChip: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Button { workspace.push(.conflicts) } label: {
            HStack(spacing: Spacing.tight) {
                Label("两个版本", icon: .conflict).labelStyle(.titleAndIcon).foregroundStyle(palette.waiting)
                Text("选择一份").foregroundStyle(palette.ink)
                Chevron(.forward).foregroundStyle(palette.ink2)
            }
            .font(Typography.secondaryBold)
            .padding(.horizontal, Spacing.inset)
            .frame(height: FloatingGlyph.face)
            .glass(in: .capsule, interactive: true)
            .pressFace(.capsule)
            .padding((FloatingGlyph.size - FloatingGlyph.face) / 2)
            .contentShape(.interaction, .rect)
        }
        .buttonStyle(PressStyle())
        .help("别处同时改了这条，请选择一份")
    }
}

/// 正写着的灵感在另一台设备上进了回收站：编辑器不关，接着敲的字照常记进它（`Workspace.leaveWhenGone`）；恢复了就回到原来的项目。
private struct TrashedChip: View {
    let card: UUID
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.item) {
            Label("另一台设备删除了这条", icon: .trash).labelStyle(.titleAndIcon).foregroundStyle(palette.ink2)
            DiscButton(title: String(localized: "恢复"), icon: .restore) { workspace.restoreCard(card) }
        }
        .font(Typography.secondaryBold)
        .padding(.leading, Spacing.inset).padding(.trailing, DiscButton.inset(in: FloatingGlyph.face))
        .frame(height: FloatingGlyph.face)
        .glass(in: .capsule)
        .padding((FloatingGlyph.size - FloatingGlyph.face) / 2)
    }
}

struct VariablesChip: View {
    let card: Card
    let editing: CardEditing
    @Environment(\.palette) private var palette
    @State private var open = BubbleSwitch()

    var body: some View {
        let names = CueVariables.names(in: editing.text)
        if let first = names.first {
            Button { open.toggle() } label: { face(first, more: names.count - 1) }
                .buttonStyle(PressStyle())
                .bubble($open, width: .fixed(Self.formWidth)) {
                    VariablesFields(card: card, names: names) { open.open = false }.padding(Spacing.group)
                }
                .help("变量取值")
                .accessibilityLabel("变量取值，共 \(names.count) 个")
        }
    }

    private func face(_ name: String, more: Int) -> some View {
        let value = card.variableValues[name].flatMap { $0.isEmpty ? nil : $0 }
        return HStack(spacing: Spacing.tight) {
            Text("{{\(name)}}").foregroundStyle(palette.ink)
            Text(value ?? String(localized: "未填")).foregroundStyle(value == nil ? palette.ink2 : palette.ink).lineLimit(1)
            if more > 0 { Text(verbatim: "+\(more)").foregroundStyle(palette.ink2) }
            Chevron(.expand).foregroundStyle(palette.ink2)
        }
        .font(Typography.secondaryBold)
        .padding(.horizontal, Spacing.inset)
        .frame(height: FloatingGlyph.face)
        .glass(in: .capsule, interactive: true)
        .pressFace(.capsule)
        .padding((FloatingGlyph.size - FloatingGlyph.face) / 2)
        .contentShape(.interaction, .rect)
    }

    private static let formWidth: CGFloat = 300
}

struct VariablesFields: View {
    let card: Card
    let names: [String]
    var submit: (() -> Void)?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(spacing: Spacing.item) {
            ForEach(names, id: \.self) { name in
                HStack(spacing: Spacing.item) {
                    Text("{{\(name)}}").foregroundStyle(palette.ink2).lineLimit(1).fixedSize().allowsHitTesting(false)
                    Field(.verbatim(""), text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }), label: .verbatim("{{\(name)}}"))
                        .textFieldStyle(.plain)
                        .foregroundStyle(palette.ink)
                }
                .font(Typography.body)
                .padding(.horizontal, Spacing.inset)
                .frame(height: ControlSize.regular.height)
                .fieldArea()
                .background(palette.fill, in: .rect(cornerRadius: Radius.field))
            }
        }
        .onAppear { values = card.variableValues }
        .onChange(of: values) { old, _ in workspace.saveVariables(values, since: old, of: card) }
        .onChange(of: card.variableValues) { old, new in
            for name in names where values[name] == old[name] { values[name] = new[name] }
        }
        .onSubmit { submit?() }
    }
}
