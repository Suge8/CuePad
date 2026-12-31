import CueEditor
import CueStore
import CueText
import SwiftUI


struct DuplicateBar: View {
    let path: String
    let tidy: LibraryTidy
    let library: AgentLibrary
    @Environment(Workspace.self) private var workspace
    @State private var working = false

    var body: some View {
        if case .duplicate(_, let copies) = tidy.kind {
            LibraryFileBar {
                PaneSegment(items: copies.map { .init(value: $0.path, verbatim: workspace.copyName($0, among: copies)) }, selection: path) {
                    workspace.openLibrary(.skill($0))
                }
                .paneSlot(.compact)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("同名技能")
                Spacer(minLength: Spacing.item)
                Button { keep() } label: { TidyLabel(title: "仅保留这份", working: working) }
                    .buttonStyle(ControlButtonStyle(kind: .primary, size: .compact))
                    .disabled(working)
            }
        }
    }

    private func keep() {
        working = true
        Task {
            await workspace.tidy([TidyOrder(tidy: tidy.id, keep: path)], in: library)
            working = false
        }
    }
}

/// 合并照那台 Mac 此刻的文件做，请求带着你看过的那一版（`TidyOrder.base`）：Mac 上先写下没存的字，手机上有没发的改动时不让合并（你的字会变成和它冲突）。
/// 标出合并稿时，有替换基础提示的那几份才多出第二行（要不要一并合并）。
struct MergeBar: View {
    let tidy: LibraryTidy
    let library: AgentLibrary
    let draft: FileDraft
    let texts: [String: String]?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var working = false

    var body: some View {
        LibraryFileBar {
            HStack(spacing: Spacing.glyph) {
                ForEach(tidy.writers, id: \.self) { $0.mark.image.foregroundStyle(palette.ink2) }
                Text(verbatim: String(localized: "\(tidy.writers.named) 有自己的一份"))
                    .font(Typography.secondary).foregroundStyle(palette.ink).lineLimit(2)
            }
            Spacer(minLength: Spacing.item)
            if draft.previewing {
                Button("取消") { draft.previewing = false }
                    .buttonStyle(ControlButtonStyle(kind: .secondary, size: .compact))
                    .disabled(working)
            }
            Button { merge() } label: { TidyLabel(title: draft.previewing ? "合并" : "合并", working: working) }
                .buttonStyle(ControlButtonStyle(kind: draft.previewing ? .primary : .secondary, size: .compact))
                .disabled(working || tidy.preview(retiring: draft.retire, texts: texts) == nil || Self.unsent(draft))
        } below: {
            let replacements = tidy.sources.map(\.origin).filter(\.replacesBasePrompt)
            if draft.previewing, !replacements.isEmpty {
                HStack(spacing: Spacing.item) {
                    ForEach(replacements, id: \.self) { origin in
                        let on = draft.retire.contains(origin)
                        Button {
                            if on { draft.retire.remove(origin) } else { draft.retire.insert(origin) }
                        } label: {
                            Text(verbatim: String(localized: "同时合并 \(workspace.replacementName(origin))")).chip(on: on)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .disabled(working)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: draft.previewing)
    }

    private func merge() {
        guard draft.previewing else {
            draft.previewing = true
            return
        }
        working = true
        Task {
            await draft.leave()
            await workspace.tidy([TidyOrder(tidy: tidy.id, retire: draft.retire, base: tidy.base)], in: library)
            working = false
            draft.previewing = false
        }
    }

    private static func unsent(_ draft: FileDraft) -> Bool {
        #if os(iOS)
        draft.dirty
        #else
        false
        #endif
    }
}

/// 两边改了同一处：各摆一行，留哪份点哪份。颜色同代码页，蓝的是他的，绿的是文件里的；两边一样的字淡下去，深的就是差在哪儿。
struct ConflictBar: View {
    let draft: FileDraft
    @Environment(\.palette) private var palette

    var body: some View {
        LibraryFileBar {
            Text(verbatim: String(localized: Self.fact)).font(Typography.secondary).foregroundStyle(palette.ink).lineLimit(2)
        } below: {
            version(\.mine, palette.signatureWash) { Button("保留我的") { Task { await draft.keepMine() } } }
            version(\.theirs, palette.diffAdded) { Button(Self.take) { draft.takeFile() } }
        }
    }

    private func version(_ side: KeyPath<TextMerge.Clash, String>, _ ground: Color, @ViewBuilder keep: () -> some View) -> some View {
        HStack(spacing: Spacing.item) {
            Group {
                if draft.clashes.allSatisfy({ $0[keyPath: side].isEmpty }) {
                    Text("已删除").font(Typography.secondary).foregroundStyle(palette.ink2)
                } else {
                    Text(draft.clashes.map { shown($0, side) }.reduce(AttributedString()) { $0.characters.isEmpty ? $1 : $0 + "\n" + $1 }).font(Typography.codeNote)
                }
            }
            .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            keep().buttonStyle(ControlButtonStyle(kind: .secondary, size: .compact))
        }
        .padding(.leading, Spacing.group).padding(.trailing, Spacing.glyph).padding(.vertical, Spacing.glyph)
        .background(ground, in: .rect(cornerRadius: Radius.block))
    }

    private func shown(_ clash: TextMerge.Clash, _ side: KeyPath<TextMerge.Clash, String>) -> AttributedString {
        let runs = TextMerge.runs(clash[keyPath: side], beside: side == \TextMerge.Clash.mine ? clash.theirs : clash.mine, limit: 800)
        return runs.enumerated().reduce(into: AttributedString()) { shown, run in
            var piece = AttributedString(run.element.differs ? run.element.text : Self.near(run.element.text, opens: run.offset == 0, closes: run.offset == runs.count - 1))
            piece.foregroundColor = run.element.differs ? palette.ink : palette.ink3
            shown += piece
        }
    }

    /// 一样的字只留挨着不同处的那一点；开头的缩进不占地方。
    private static func near(_ text: String, opens: Bool, closes: Bool) -> String {
        let text = opens ? text.drop(while: \.isWhitespace) : text[...]
        return text.count > 24 ? (opens ? "" : text.prefix(12)) + "…" + (closes ? "" : text.suffix(12)) : String(text)
    }

    #if os(macOS)
    private static let fact: LocalizedStringResource = "文件已在别处修改"
    private static let take: LocalizedStringResource = "使用文件版本"
    #else
    private static let fact: LocalizedStringResource = "两边改了同一处"
    private static let take: LocalizedStringResource = "使用 Mac 版本"
    #endif
}

struct LibraryFileBar<Content: View, Below: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var below: Below

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            HStack(spacing: Spacing.item) { content }.frame(minHeight: ControlSize.compact.height)
            below
        }
    }
}

extension LibraryFileBar where Below == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, below: { EmptyView() })
    }
}

struct MergePreview: View {
    let blocks: [(text: String, incoming: Bool)]
    let theme: CueEditorTheme
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    private var resolvedTheme: CueEditorTheme {
        #if os(iOS)
        theme.scaled(for: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize)))
        #else
        theme
        #endif
    }

    /// 与提示条同在整页的滚动区里（`LibraryFileBody`），自己不套滚动区。
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                HStack(alignment: .top, spacing: Self.gap) {
                    Capsule().fill(block.incoming ? palette.ink2 : .clear).frame(width: Self.bar)
                    text(block.text).foregroundStyle(palette.ink).lineSpacing(resolvedTheme.lineSpacing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, Spacing.tight).padding(.trailing, Spacing.tight).padding(.leading, Self.mark)
                .background(block.incoming ? palette.bubble : .clear, in: .rect(cornerRadius: Radius.chip))
                .padding(.leading, -(Self.mark + Self.bar + Self.gap))
                .accessibilityElement(children: .combine)
                .accessibilityHint(block.incoming ? String(localized: "将合并") : "")
            }
        }
        .padding(.vertical, Spacing.group)
        .frame(maxWidth: theme.maxTextWidth, alignment: .leading)
        .padding(.horizontal, theme.horizontalInset)
        .frame(maxWidth: .infinity)
        .alwaysSelectable()
    }

    private static let mark: CGFloat = 4
    private static let bar: CGFloat = 3
    private static let gap = Spacing.item

    private func text(_ block: String) -> Text {
        let marks = block.prefix { $0 == "#" }
        guard !marks.isEmpty, !block.contains("\n"), block.dropFirst(marks.count).first == " " else {
            return Text(verbatim: block).font(Font(resolvedTheme.font as CTFont))
        }
        return Text("\(Text(verbatim: String(marks) + " ").foregroundStyle(palette.ink3))\(Text(verbatim: String(block.dropFirst(marks.count + 1))))")
            .font(Font(resolvedTheme.headingFont as CTFont))
    }
}

struct SkillFields: View {
    let draft: FileDraft
    let problem: SkillProblem?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Field("名字", text: Binding(get: { draft.name }, set: { draft.changed(name: $0) }))
                .textFieldStyle(.plain).font(Self.nameFont).foregroundStyle(palette.ink)
            if problem?.field == .name, let problem { ProblemLine(problem: problem) }
            Field("使用场景", text: Binding(get: { draft.summary }, set: { draft.changed(summary: $0) }), axis: .vertical)
                .textFieldStyle(.plain).font(Self.summaryFont).foregroundStyle(palette.ink2).lineLimit(1...4)
            if problem?.field == .description, let problem { ProblemLine(problem: problem) }
            if let problem, problem.field == nil { ProblemLine(problem: problem) }
        }
    }

    private static let nameFont = Typography.heading
    private static let summaryFont = Typography.body
}

private struct ProblemLine: View {
    let problem: SkillProblem
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
            FailureMark()
            Text(verbatim: problem.description).foregroundStyle(palette.ink2)
        }
        .font(Typography.meta)
    }
}
