import CueStore
import SwiftUI

struct ProjectWall: View {
    let data: ProjectPageData
    let arrangement: WallArrangement
    @State private var adding = false
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @State private var born: UUID?
    @Environment(\.zoomNamespace) private var zoom
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @Environment(Workspace.self) private var workspace
    #if os(macOS)
    @Environment(AppServices.self) private var services
    #endif

    private var minColumnWidth: CGFloat {
        #if os(iOS)
        if sizeClass == .compact { return 150 }
        #endif
        return 208
    }

    private var spacing: CGFloat {
        #if os(iOS)
        if sizeClass == .compact { return Spacing.group }
        #endif
        return Spacing.block
    }

    var body: some View {
        #if os(iOS)
        let held = born
        #else
        let held = UUID?.none
        #endif
        let shown = arrangement.cards.filter { data.entries[$0] != nil && $0 != held }
        VStack(alignment: .leading, spacing: Spacing.section) {
            LazyVGrid(columns: [GridItem(typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: minColumnWidth), spacing: spacing)], spacing: spacing) {
                AddIdea(data: data, action: add)
                    #if os(iOS)
                    .zoomSource(born ?? Project.defaultID, in: zoom)
                    #endif
                // 一张卡是一整块挪过去的（`geometryGroup`）：不然卡的底在滑，里面的字已经按新的宽排好、先到了，看着像字从卡上掉下来
                ForEach(shown.compactMap { data.entries[$0] }) { IdeaTile(entry: $0).geometryGroup().transition(.opacity) }
            }
            .animation(Motion.travel, value: shown)
            #if os(macOS)
            if data.cards.isEmpty, services.syncing.showsCatchingUp { SyncingLabel().font(Typography.secondary) }
            #endif
        }
    }

    #if os(iOS)
    /// 系统放大转场走完（约半秒）再留一点余量。
    private static var zoomSettle: Duration { .milliseconds(700) }
    #endif

    private func add() {
        guard !adding else { return }
        adding = true
        let project = data.project?.id ?? Project.defaultID
        workspace.attempt {
            defer { adding = false }
            let card = try await workspace.createCard(in: project)
            #if os(iOS)
            born = card.id
            await NextFrame.wait()
            #endif
            workspace.open(card)
            #if os(iOS)
            try? await Task.sleep(for: Self.zoomSettle)
            born = nil
            #endif
        }
    }
}

private struct AddIdea: View {
    let data: ProjectPageData
    let action: () -> Void
    @Environment(Workspace.self) private var workspace
    private var agents: AgentLinks { workspace.agentLinks }

    var body: some View { AddIdeaTile(mood: mood, action: action) }

    private var mood: CueBeat {
        let waits = data.tasks.ordered.contains { workspace.agent(of: $0.id, in: agents)?.shown.needsYou ?? false }
        if waits { return .waiting }
        return data.doneCount > 0 && data.tasks.isEmpty ? .done : .resting
    }
}

extension WallArrangement {
    static func rearrange(_ arrangement: Binding<WallArrangement?>, with data: ProjectPageData) {
        let last = arrangement.wrappedValue, next = WallArrangement(data.cards, after: last)
        guard next != last else { return }
        withAnimation(last == nil ? nil : Motion.travel) { arrangement.wrappedValue = next }
    }
}
