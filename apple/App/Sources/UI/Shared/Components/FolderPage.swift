import CueStore
import SwiftUI

/// 打开一个文件夹：整页都是里面的灵感，三端同一页。栏头在宽屏由 `WideColumnHead` 画。
struct FolderPage: View {
    let folderID: UUID
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var tiles: [UUID: WallTile]?
    @State private var arrangement: WallArrangement?
    @State private var dealing: Dealing?
    @PageActive private var active

    var body: some View {
        let folder = workspace.catalog?.folder(folderID)
        ScrollView {
            if let folder, let tiles, let arrangement {
                IdeaGrid(project: folder.projectID, folder: folderID, tiles: tiles, arrangement: arrangement, dealing: dealing, adds: !folder.isArchived)
                    .padding(.horizontal, Spacing.page).padding(.top, Self.top).padding(.bottom, Self.bottom)
                    .cardDragStage()
            }
        }
        #if os(macOS)
        .underGlass()
        .selectsCards(arrangement?.tiles)
        #else
        .floatingHeader(.verbatim(folder?.name ?? "")) {
            if let folder { CardActions(card: folder.card) }
        } detail: {
        } trailing: {
        }
        #endif
        .observing(services.store, id: folderID, into: Binding(get: { tiles }, set: { tiles = $0; rearrange() }), onError: workspace.fail) { [folderID] store in
            WallTile.keyed(try store.ideas(in: folderID).map { WallTile($0) })
        }
        .onDayChange { rearrange() }
        .onChange(of: active, initial: true) { if active { deal() } }
    }

    #if os(macOS)
    private static let top = Spacing.pageTop
    /// 选卡时那一条（`SelectionBar`）浮在底下，最后一排要滚得出来。
    private static let bottom = Spacing.vacant
    #else
    private static let top: CGFloat = 0
    private static let bottom = Spacing.section
    #endif

    /// 宽屏在墙上点开时，里面的卡从点的那一处散开、落到各自的位置。手机是系统的放大转场；从别处打开（搜索、归档、路径）直接就位。
    private func deal() {
        guard workspace.unpacking == folderID else { return }
        workspace.unpacking = nil
        guard workspace.layout == .wide, !Motion.reduced, let point = workspace.press.point else { return }
        dealing = Dealing(from: point, spread: 0)
        Task {
            // 先画出收成一叠的那一帧，散开才有起点
            await NextFrame.wait()
            withAnimation(Motion.travel) { dealing?.spread = 1 } completion: { dealing = nil }
        }
    }

    private func rearrange() {
        if let tiles { WallArrangement.rearrange($arrangement, with: tiles) }
    }
}

/// 从一叠散开到各自的位置：散到几成。只挪不缩放，缩放时字每帧重新栅格化。
nonisolated struct Dealing: Equatable {
    let from: CGPoint
    /// `from` 是哪个坐标系里的，没有就是全局。
    var space: String?
    var spread: CGFloat
}

extension View {
    nonisolated func dealt(_ dealing: Dealing?) -> some View {
        visualEffect { effect, proxy in
            guard let dealing else { return effect.offset(.zero) }
            let frame = dealing.space.map { proxy.frame(in: .named($0)) } ?? proxy.frame(in: .global), away = 1 - dealing.spread
            return effect.offset(CGSize(width: (dealing.from.x - frame.midX) * away, height: (dealing.from.y - frame.midY) * away))
        }
    }
}
