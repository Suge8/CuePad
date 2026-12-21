import SwiftUI

/// 回收站：Mac 与 iPad 宽屏同一页（页头的"清空"在栏头 `WideColumnHead`），手机是 `TrashScreen`。
struct TrashPage: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var data: TrashSummary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.part) {
                if let data { content(data) }
            }
            .storedList()
        }
        .emptyTrashConfirmation(workspace)
        // 恢复、删掉一行：那一行（或只剩它的那一组）先在原处淡掉让开（`Motion.yield`），下面的再平移上来；同时走的话移上来的压在正淡出的字上
        .observing(services.store, into: $data, animation: Motion.spatial(Motion.nudge.delay(Motion.Fade.yield), reduceMotion: reduceMotion), onError: workspace.fail) { store in
            try TrashSummary.read(from: store)
        }
    }

    @ViewBuilder
    private func content(_ data: TrashSummary) -> some View {
        if data.isEmpty {
            EmptyState(mascot: .trash, title: "没有删掉的东西")
        }
        if !data.projects.isEmpty {
            group { SectionHeader("项目") } rows: {
                ForEach(data.projects) { item in
                    TrashRow(item: item, restore: { workspace.restore(item) }, purge: { workspace.purge(item) }) {
                        ProjectGlyph(project: item.project)
                    }
                    .transition(stored)
                }
            }
        }
        ForEach(data.runs) { run in
            group { ProjectRunHeader(project: data.project(of: run, in: workspace.catalog), count: run.items.count) } rows: {
                ForEach(run.items) { item in
                    TrashRow(item: item, restore: { workspace.restore(item) }, purge: { workspace.purge(item) }) {
                        if let card = item.card { CardKindMark(card: card) }
                    }
                    .transition(stored)
                }
            }
        }
    }

    private var stored: AnyTransition {
        .asymmetric(insertion: Motion.appear(reduceMotion: reduceMotion), removal: .opacity.animation(Motion.yield))
    }

    private func group(@ViewBuilder header: () -> some View, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            header()
            VStack(spacing: 0) { rows() }
        }
        .transition(stored)
    }
}

private struct TrashRow<Mark: View>: View {
    let item: TrashItem
    let restore: () -> Void
    let purge: () -> Void
    @ViewBuilder let mark: Mark
    @State private var confirming = false

    var body: some View {
        StoredRow(title: item.title, detail: item.detail, stamp: item.deletedAt) {
            mark
        } actions: {
            Button("恢复", icon: .restore, action: restore).help("恢复")
            Button("永久删除…", icon: .trash, role: .destructive) { confirming = true }.help("永久删除")
        }
        .contextMenu {
            Button(LocalizedStringResource("恢复", table: "Menu"), icon: .restore, action: restore).menuIcons()
            Divider()
            Button(LocalizedStringResource("永久删除…", table: "Menu"), icon: .trash, role: .destructive) { confirming = true }.menuIcons()
        }
        .dialog("永久删除「\(item.title)」？", isPresented: $confirming, message: "此操作无法撤销。", buttons: [
            DialogButton(title: "永久删除", role: .destructive) { purge() }
        ])
    }
}
