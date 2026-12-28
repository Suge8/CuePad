import CueEditor
import CueStore
import SwiftUI

/// 宽屏上的一条灵感，只此一份：并排的一块、点开盖在页上的那一层（`CoverLayer`）都是它。
/// 盖着时（`covers`）它还不是这一排里的一块：收起是合上这一层，胶囊旁多一颗钮把它放到旁边并排。
struct IdeaPane: View {
    let cardID: UUID
    var covers = false
    let close: () -> Void
    /// 编辑器挂上后的下一帧报一次：盖上来的那一层等它再淡入。
    var ready: (() -> Void)?
    /// 正文已交给飞回卡上的纸（`CardFlight.home`）：这里不再画，只剩栏头随盖层淡掉。
    var handedOff = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var card: Card?
    @State private var editing: CardEditing?
    @State private var sharing = InspirationSharing()

    var body: some View {
        ZStack(alignment: .top) {
            if let card, let editing {
                editor(card, editing).padding(.top, Self.editorTop).opacity(handedOff ? 0 : 1)
            }
            head
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.desk.ignoresSafeArea())
        .modifier(InspirationSharePresentation(sharing: sharing, editing: editing))
        .ideaEditing(cardID, card: $card, editing: $editing, made: { editing in
            Task {
                await NextFrame.wait()
                if covers {
                    if editing.initialText.isEmpty { editing.handle.focus() }
                    workspace.cardFlight.opened(cardID) { [weak handle = editing.handle] in handle?.face() }
                }
                ready?()
            }
        }, gone: close)
    }

    private static let editorTop = Chrome.band + Spacing.item

    /// 盖在 `cover`（窗口坐标）上时编辑器挂上后的第一屏：正文那一块的框、字从哪起，和屏外画它的那一步（`CardFlight` 飞来时纸上换成它）。
    static func firstScreen(_ card: Card, cover: CGRect, in window: PlatformWindow, palette: Palette, workspace: Workspace)
        -> (page: CGRect, text: CGPoint, draw: () -> FlightFace?)
    {
        let text = CardEditing.initialText(card, unsaved: workspace.unsavedBodies[card.id]), files = workspace.services.store.files
        #if os(macOS)
        let page = CGRect(x: cover.minX, y: cover.minY, width: cover.width, height: cover.height - editorTop)
        #else
        let page = CGRect(x: cover.minX, y: cover.minY + editorTop, width: cover.width, height: cover.height - editorTop)
        #endif
        let screen = CardEditing.Handle.firstScreen(text, theme: theme(palette), files: files, frame: page, in: window)
        return (page, screen.text, screen.draw)
    }

    private static func theme(_ palette: Palette) -> CueEditorTheme {
        CueEditorTheme.inspiration(palette, horizontalInset: Spacing.page, maxTextWidth: InspirationPaper.textWidth)
    }

    @ViewBuilder private func editor(_ card: Card, _ editing: CardEditing) -> some View {
        let theme = Self.theme(palette)
        #if os(macOS)
        editing.field(card, theme: theme)
        #else
        CardTextField(card: card, editing: editing, theme: theme)
        #endif
    }

    private var head: some View {
        PaneHead {
            PaneTitle(crumb: .init(card.flatMap { workspace.catalog?.project($0.projectID) }, in: workspace), title: editing?.title ?? "", handle: .card(cardID), close: close) {
                if let card, let editing { InspirationEditorActions(card: card, editing: editing, sharing: sharing) }
            } tools: {
                if covers { BesideTool(cardID: cardID) }
            }
        }
    }
}

/// 把盖着的这条灵感放到底下那一块的右边并排：底下是会话就是边聊边看。也可以直接拖它的胶囊。
private struct BesideTool: View {
    let cardID: UUID
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let under = workspace.pane(in: workspace.pageHost)
        if under?.standsAlone == false {
            HeadTool(label: under?.session == nil ? "并排打开" : "并排打开", icon: .rightColumn) {
                let fits = workspace.wideShown < workspace.wideRoom
                if !fits || !workspace.drop(.card(cardID), at: workspace.pageHost.index + 1, replacing: false) { workspace.say("窗口太窄，放不下并排", tone: .failure) }
            }
        }
    }
}

#if os(iOS)
/// 手机上的边聊边看：挑一个会话，灵感停在它的回复框上方。
struct ChatAlongsideButton: View {
    let cardID: UUID
    var editing: CardEditing?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button("并排打开", icon: .rightColumn) {
            workspace.attempt { [workspace, editing, cardID] in
                _ = try await editing?.flushed()
                workspace.pickDock(cardID)
            }
        }
        .disabled(editing?.text.isEmpty != false)
    }
}
#endif
