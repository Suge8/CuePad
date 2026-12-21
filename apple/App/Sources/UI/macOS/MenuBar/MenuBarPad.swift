#if os(macOS)
import CueStore
import SwiftUI

struct MenuBarPad: View {
    var open: (Route) -> Void = { _ in }
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var capture = CaptureState()
    @State private var quotaOpen = DebugHooks.quotaOpen

    static let blockPadding = Spacing.block

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            if workspace.isLibraryReady { cueRow }
            if quotaOpen { QuotaDetail().modifier(Block()) }
            let rows = workspace.openWork
            if !rows.isEmpty {
                MenuBarLive(rows: rows, open: open)
                    .modifier(Block(scrolls: true))
                    .layoutPriority(-1)
            }
            if workspace.isLibraryReady {
                CaptureComposer(state: $capture, defaultProject: workspace.currentProject)
            } else if let failure = workspace.catalogFailure {
                VStack(alignment: .leading, spacing: Spacing.item) {
                    Label { Text("读不出资料库") } icon: { FailureMark() }.font(Typography.secondaryBold)
                    Text(failure).font(Typography.meta).foregroundStyle(palette.ink2).lineLimit(4)
                    Button("重试") { workspace.retryCatalog() }
                }
                .foregroundStyle(palette.ink)
                .modifier(Block())
            }
        }
        .frame(width: 360)
    }

    private var cueRow: some View {
        CueStatusRow {
            QuotaGlance(open: quotaOpen, height: 28) { quotaOpen.toggle() }.refreshesQuota(open: quotaOpen)
        }
        .contentShape(.rect)
        .onTapGesture { open(.cue) }
        .accessibilityAction(named: "打开 \(workspace.cue.name)") { open(.cue) }
        .modifier(Block())
    }

    /// `scrolls`：里面是滚动的列表，底边距由列表自己留在滚动内容里（`MenuBarLive`），放不下时行滚到卡的圆角边上才裁掉，不在卡底空着的那一截里被一刀切断。
    private struct Block: ViewModifier {
        var scrolls = false

        func body(content: Content) -> some View {
            content
                .padding(scrolls ? [.top, .horizontal] : .all, MenuBarPad.blockPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glass(in: .rect(cornerRadius: Radius.sheet))
        }
    }
}
#endif
