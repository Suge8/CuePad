#if os(iOS)
import CueStore
import SwiftUI

/// 进展、项目两格根页的那一排：左边是别处的去处与更新，右边是额度；这一页自己的钮由页交给页头（`floatingHeader`），排在最右。
/// 提示盖上页头时这几颗让开，最右那颗留着（`NoticeBanner` 给它留了位）。
struct NarrowRootBar: ViewModifier {
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let givesWay = workspace.noticeOnHead
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) { PlacesMenu().modifier(GiveWay(hidden: givesWay)) }
            // 没有更新时不占一项：空着的一项系统照样给它画一颗玻璃
            if UpdateOffer(workspace.services) != nil {
                ToolbarItem(placement: .topBarLeading) { UpdateButton().modifier(GiveWay(hidden: givesWay)) }
            }
            ToolbarItem(placement: .topBarTrailing) { QuotaButton().modifier(GiveWay(hidden: givesWay)) }
        }
        .animation(NoticeBanner.giveWay(givesWay), value: givesWay)
    }
}

struct PlacesMenu: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        Menu {
            Button("搜索", icon: .search) { workspace.openSearch() }
            Divider()
            Button("归档", icon: .archive) { workspace.push(.archive) }
            Button("回收站", icon: .trash) { workspace.push(.trash) }
            Divider()
            Button { workspace.push(.settings) } label: {
                Label("设置", icon: .settings)
                if let alert = services.syncing.macAlert { Text(alert.title) }
            }
        } label: {
            Label { Text("更多") } icon: { Image(.more).imageScale(.large).frame(width: Chrome.icon, height: Chrome.icon) }
        }
        .menuStyle(.button)
        .help(Text("更多"))
        .accessibilityValue(services.syncing.macAlert?.title ?? "")
    }
}

/// 页头这一排只放最紧的一家，读屏照样念前三家。
private struct QuotaButton: View {
    /// 系统玻璃胶囊钮左右留的边比圆钮宽这么多（iOS 27 模拟器量的）：收回来，一家一个数时与旁边的圆钮同宽
    private static let capsuleTrim: CGFloat = 5
    @State private var open = false
    @Environment(AppServices.self) private var services

    var body: some View {
        let quotas = services.accountQuotas.items
        Button { open.toggle() } label: {
            Moments(next: quotas.nextReset(after:)) { now in
                let entries = QuotaMeter.glance(quotas, inUse: services.quotasInUse, at: now)
                QuotaGlanceFace(entries: QuotaGlance.tightest(1, of: entries), spoken: entries.prefix(3), percent: false)
            }
            .frame(minWidth: GlassIconLabel.face, minHeight: GlassIconLabel.face)
            .padding(.horizontal, -Self.capsuleTrim)
        }
        .buttonBorderShape(.capsule)
        .help(Text("额度"))
        .accessibilityHint(quotas.isEmpty ? "看怎么才会有额度" : "看每个窗口还剩多少、几时重置")
        .popup(isPresented: $open) { QuotaDetail().padding(Spacing.panel) }
        .debugExposesQuota { open.toggle() }
        .refreshesQuota(open: open)
    }
}

private struct GiveWay: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).readerHidden(hidden)
    }
}

#endif
