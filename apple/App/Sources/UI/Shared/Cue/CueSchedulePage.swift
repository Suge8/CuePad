import CueStore
import SwiftUI

struct CueSchedulePage: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.closePanel) private var close
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var shown: ScheduleShown?
    @State private var text = ""
    @State private var draft = ScheduleDraft()
    @State private var picking = DebugHooks.scheduleOpen
    @State private var ending: CueMemoryLine?
    @State private var rescheduling: Rescheduling?
    @FocusState private var adding: Bool

    var body: some View {
        page
            .animation(Motion.nudge, value: shown?.schedules ?? [])
            .animation(Motion.nudge, value: rescheduling?.id)
            .animation(Motion.nudge, value: picking)
            .observing(services.store, into: $shown, onError: workspace.fail) { try ScheduleShown.read($0) }
            .stopScheduleDialog($ending)
    }

    #if os(macOS)
    private var page: some View {
        list
            .safeAreaPadding(.top, ScheduleMetrics.top)
            .contentMargins(.top, -ScheduleMetrics.top, for: .scrollIndicators)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: Spacing.item) {
                    HelpButton { help }
                    PanelCloseButton()
                }
                .padding(Spacing.group)
            }
            .frame(width: 480).frame(maxHeight: 600)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("定时")
    }
    #else
    private var page: some View {
        NavigationStack {
            list
                .background(palette.desk)
                .navigationTitle("定时")
                // 标题只给读屏与多任务，顶上不写：移除标题项只去掉小标题，大标题还要靠 inline 才不出现
                .toolbar(removing: .title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭", icon: .close, role: .cancel) { close() } }
                    ToolbarItem(placement: .primaryAction) { BarHelpButton { help } }
                }
        }
        .presentationDetents([.large])
    }
    #endif

    private var help: some View {
        let name = workspace.cue.name, host = workspace.cue.hostName ?? MacAgents.unnamed
        return Text(verbatim: String(localized: "到点时，\(name) 在「\(host)」上照这句话去做；挂在任务上的，到点开工那件任务。也可以直接跟 \(name) 说，比如「每天早上 8 点汇总进展」。"))
            .font(Typography.secondary).foregroundStyle(palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 260, alignment: .leading)
            .padding(Spacing.block)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown?.schedules ?? []) { row($0).transition(.opacity) }
            }
            .padding(.horizontal, ScheduleMetrics.margin)
            .padding(.top, Spacing.item).padding(.bottom, Spacing.group)
        }
        .scrollEdgeEffectHidden()
        .overlay {
            if shown?.schedules.isEmpty == true {
                EmptyState(mascot: .empty, title: "还没有定时", message: "跟 \(workspace.cue.name) 说「每天早上 8 点汇总进展」，它就会到点去做").padding(Spacing.panel)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            field
                .padding(.horizontal, Spacing.block)
                .fieldArea()
                .containerShape(.rect(cornerRadius: Radius.field))
                .glass(in: .rect(cornerRadius: Radius.field))
                .padding(.horizontal, Spacing.block)
                .padding(.bottom, -ScheduleMetrics.field / 2)
        }
        .padding(.bottom, ScheduleMetrics.fieldBottom + ScheduleMetrics.field / 2)
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            if picking {
                ScheduleEditor(text: "", draft: $draft, savable: CueMemoryLine.fits(text), save: add, cancel: { picking = false })
                    .padding(.top, Spacing.group)
            }
            let stacked = typeSize.isAccessibilitySize
            let line = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: Spacing.item))
            line {
                HStack(spacing: Spacing.item) {
                    Image(.add).font(Glyph.row).foregroundStyle(palette.ink2).readerHidden(true).allowsHitTesting(false)
                    Field("到时候做什么", text: $text).textFieldStyle(.plain).font(Typography.body)
                        .focused($adding)
                        .onSubmit(add)
                        .accessibilityLabel("新定时")
                }
                Button { picking.toggle() } label: {
                    let when = ScheduleText.when(draft)
                    Label { Text(verbatim: "\(when.day) \(when.time)").lineLimit(1).minimumScaleFactor(stacked ? 0.6 : 1) } icon: { Image(.schedule) }
                        .chip(on: picking, size: .compact)
                        .fixedSize(horizontal: !stacked, vertical: true)
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("选几点")
            }
            .padding(.vertical, stacked ? Spacing.item : 0)
            .frame(minHeight: ScheduleMetrics.field)
        }
    }

    @ViewBuilder private func row(_ item: CueScheduled) -> some View {
        let line = item.line, id = line.id
        if let editing = rescheduling, editing.id == id {
            ScheduleEditor(
                text: line.text, draft: Binding { rescheduling?.draft ?? editing.draft } set: { rescheduling?.draft = $0 },
                save: {
                    workspace.rescheduleCueLine(id, rescheduling?.draft ?? editing.draft)
                    rescheduling = nil
                },
                cancel: { rescheduling = nil }, end: { ending = line }
            )
            .padding(.vertical, Spacing.item)
        } else {
            let task = line.task.flatMap { shown?.tasks[$0] }.map { String(localized: "开工「\($0)」") }
            let late = item.last.flatMap { $0.late ? ScheduleText.missed($0) : nil }
            let note = Dotted(ScheduleText.days(line), ScheduleText.overdue(line), task, late)
            let edit = { rescheduling = Rescheduling(id: id, draft: ScheduleDraft(line)) }
            MemoryRow(
                line: line, about: Dotted(ScheduleText.time(line), note.visible), hint: "改定时", edit: edit,
                actions: [
                    RowAction("改", menu: LocalizedStringResource("改", table: "Menu"), icon: .write, run: edit),
                    RowAction("不再定时", menu: LocalizedStringResource("不再定时", table: "Menu"), icon: .trash, tone: .destructive) { ending = line },
                ]
            ) {
                ScheduleWords(line: line, note: note)
            }
        }
    }

    private func add() {
        guard CueMemoryLine.fits(text), draft.valid() else { return }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines), schedule = draft
        workspace.attempt {
            try await workspace.noteCueLine(line, schedule: schedule)
            text = ""
            picking = false
            draft = ScheduleDraft()
            adding = true
        }
    }
}

nonisolated private struct ScheduleShown: Equatable, Sendable {
    var schedules: [CueScheduled]
    var tasks: [UUID: String]

    static func read(_ store: isolated CueStore) throws -> ScheduleShown {
        let schedules = try store.cueSchedules()
        var tasks: [UUID: String] = [:]
        for id in Set(schedules.compactMap(\.line.task)) { tasks[id] = try store.card(id).map { try store.name(of: $0).title } }
        return ScheduleShown(schedules: schedules, tasks: tasks)
    }
}

private struct Rescheduling: Equatable {
    let id: UUID
    var draft: ScheduleDraft
}

/// 几点、做什么，底下一行是哪天做、挂在哪件任务上。
private struct ScheduleWords: View {
    let line: CueMemoryLine
    let note: Dotted
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
            ZStack(alignment: .leading) {
                ForEach([10, 22], id: \.self) { Text(verbatim: ScheduleText.clock(hour: $0, minute: 58)).hidden() }
                Text(verbatim: ScheduleText.time(line)).foregroundStyle(palette.ink)
            }
            .font(ScheduleMetrics.time)
            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(verbatim: line.text).font(Typography.body).foregroundStyle(palette.ink)
                Group {
                    #if os(macOS)
                    Text("\(Text(unwidowed: note))\(MemoryHoverActions.room)")
                    #else
                    Text(unwidowed: note)
                    #endif
                }
                .font(Typography.meta).foregroundStyle(palette.ink3)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private enum ScheduleMetrics {
    #if os(macOS)
    static let time = Typography.bodyStrong
    static let margin = Spacing.panel
    static let top: CGFloat = 48
    static let field: CGFloat = 44
    static let fieldBottom = Spacing.block
    #else
    static let time = Typography.title
    static let margin = Spacing.panel + Spacing.tight
    static let field: CGFloat = 50
    static let fieldBottom = Spacing.item
    #endif
}
