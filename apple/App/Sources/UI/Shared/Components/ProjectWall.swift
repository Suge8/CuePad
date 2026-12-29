import CueStore
import SwiftUI

struct ProjectWall: View {
    let data: ProjectPageData
    let arrangement: WallArrangement
    @Environment(Workspace.self) private var workspace
    #if os(macOS)
    @Environment(AppServices.self) private var services
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.section) {
            IdeaGrid(project: data.project?.id ?? Project.defaultID, tiles: data.wall, arrangement: arrangement, mood: mood)
            #if os(macOS)
            if data.wall.isEmpty, services.syncing.showsCatchingUp { SyncingLabel().font(Typography.secondary) }
            #endif
        }
    }

    private var mood: CueBeat {
        let agents = workspace.agentLinks
        let waits = data.tasks.ordered.contains { workspace.agent(of: $0.id, in: agents)?.shown.needsYou ?? false }
        if waits { return .waiting }
        return data.doneCount > 0 && data.tasks.isEmpty ? .done : .resting
    }
}

/// 一面墙：最前一格添加灵感，后面是灵感与文件夹。项目页与文件夹里是同一面。
struct IdeaGrid: View {
    let project: UUID
    var folder: UUID?
    let tiles: [UUID: WallTile]
    let arrangement: WallArrangement
    var mood = CueBeat.resting
    var dealing: Dealing?
    var adds = true
    @State private var adding = false
    @State private var aim = WallAim()
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @State private var born: UUID?
    @Environment(\.zoomNamespace) private var zoom
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @Environment(Workspace.self) private var workspace

    /// 一格至少多宽
    static let narrow: CGFloat = 150, wide: CGFloat = 208

    private var minColumnWidth: CGFloat {
        #if os(iOS)
        if sizeClass == .compact { return Self.narrow }
        #endif
        return Self.wide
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
        let shown = arrangement.tiles.filter { tiles[$0] != nil && $0 != held }
        LazyVGrid(columns: [GridItem(typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: minColumnWidth), spacing: spacing)], spacing: spacing) {
            if adds {
                AddIdeaTile(mood: mood, action: add)
                    #if os(iOS)
                    .zoomSource(born ?? Project.defaultID, in: zoom)
                    #endif
            }
            // 一张卡是一整块挪过去的（`geometryGroup`）：不然卡的底在滑，里面的字已经按新的宽排好、先到了，看着像字从卡上掉下来
            ForEach(shown.compactMap { tiles[$0] }) { tile in
                Group {
                    if folder != nil {
                        IdeaTile(entry: tile.entry).dealt(dealing)
                    } else if tile.card.isFolder {
                        FolderTile(tile: tile, aim: aim).wallSpot(tile.id, aim)
                    } else {
                        IdeaTile(entry: tile.entry).pockets(tile.id, aim)
                    }
                }
                .geometryGroup().transition(workspace.stacking.transition(of: tile.id))
                // 收成一叠时新的在上，和文件夹露头的那张是同一张
                .zIndex(folder == nil ? workspace.stacking.forming?.folder == tile.id ? 1 : 0 : tile.movedAt.timeIntervalSinceReferenceDate)
            }
        }
        .animation(Motion.travel, value: shown)
        .wallDrop(aim, tiles: folder == nil ? tiles : [:])
    }

    #if os(iOS)
    /// 系统放大转场走完（约半秒）再留一点余量。
    private static var zoomSettle: Duration { .milliseconds(700) }
    #endif

    private func add() {
        guard !adding else { return }
        adding = true
        workspace.attempt {
            defer { adding = false }
            let card = try await workspace.createCard(in: project, folder: folder)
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

extension WallArrangement {
    static func rearrange(_ arrangement: Binding<WallArrangement?>, with tiles: [UUID: WallTile]) {
        let last = arrangement.wrappedValue, next = WallArrangement(tiles.values, after: last)
        guard next != last else { return }
        withAnimation(last == nil ? nil : Motion.travel) { arrangement.wrappedValue = next }
    }
}
