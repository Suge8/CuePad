#if os(iOS)
import CueStore
import SwiftUI

struct NarrowRoot: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        NavigationStack(path: Binding(get: { workspace.path }, set: workspace.setNarrowPath)) {
            NarrowHome()
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
    }
}

private struct NarrowHome: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var slide = NarrowSlide()
    @State private var firstFrameDrawn = false

    var body: some View {
        GeometryReader { geometry in
            let open = workspace.sidebarOpen
            ZStack {
                NarrowCue()
                    .modifier(NarrowPlacement(slide: slide, width: geometry.size.width, sidebar: false, open: open))
                    .environment(\.pageActive, !open && workspace.path.isEmpty)
                // 藏着的侧栏不进启动的第一帧：真机（17 Pro）冷启动排第一帧要 1.15 秒，它在里面；等 Cue 页上屏再排，划出来时照样已经在。
                if open || firstFrameDrawn {
                    NarrowSidebar()
                        .modifier(NarrowPlacement(slide: slide, width: geometry.size.width, sidebar: true, open: open))
                        .environment(\.pageActive, open && workspace.path.isEmpty)
                }
            }
            .contentShape(.rect)
            .gesture(NarrowPan(slide: slide, workspace: workspace, reduceMotion: reduceMotion))
        }
        .task {
            await NextFrame.drawn()
            firstFrameDrawn = true
        }
        .onChange(of: workspace.sidebarOpen, initial: true) { old, open in
            slide.set(open: open, reduceMotion: reduceMotion)
            // 换了一层给读屏：等这一帧把藏起的那层交出去再报，焦点才落到新的一层，不留在藏起的钮上
            if old != open { Task { await NextFrame.drawn(); AccessibilityNotification.ScreenChanged(nil).post() } }
        }
        .background { NarrowKeyboard(sidebarOpen: workspace.sidebarOpen) }
    }
}

private struct NarrowCue: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ModalHost.self) private var host: ModalHost?
    @Environment(\.palette) private var palette

    var body: some View {
        let panelOpen = host?.modal?.inPage == true
        RouteView(route: .cue)
            .environment(\.headerHost, .page)
            .background(palette.desk.ignoresSafeArea())
            .overlay {
                SessionRail(data: workspace.services.sessionFeed.rail, form: .phone, pulse: workspace.pulse) { session, _ in
                    workspace.openSession(session.id, sessionID: session.sessionID)
                }
                .safeAreaPadding(.top, CueHeader.height + Bars.contentGap)
                .safeAreaPadding(.bottom, ComposerMetrics.slot + Spacing.block)
                .opacity(panelOpen ? 0 : 1)
                .allowsHitTesting(!panelOpen)
                .readerHidden(panelOpen)
                .animation(Motion.fade, value: panelOpen)
            }
    }
}

private struct NarrowSidebar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var mounted: Set<NavigationPane> = []

    var body: some View {
        let pane = workspace.navigationPane
        ZStack {
            if mounted.contains(.projects) || pane == .projects {
                page(.shelf, pane: .projects)
            }
            if mounted.contains(.progress) || pane == .progress {
                page(.progress, pane: .progress)
            }
        }
        .overlay(alignment: .top) { NarrowSidebarBar() }
        .background(palette.desk.ignoresSafeArea())
        .onChange(of: pane, initial: true) { mounted.insert(pane) }
    }

    private func page(_ route: Route, pane: NavigationPane) -> some View {
        let shown = workspace.navigationPane == pane
        return RouteView(route: route)
            .environment(\.headerHost, .sidebar)
            .environment(\.pagePrefetch, true)
            .environment(\.pageActive, shown && workspace.sidebarOpen && workspace.path.isEmpty)
            .paneTurn(pane == .projects ? 0 : 1, of: workspace.navigationPane == .projects ? 0 : 1)
    }

}

private struct NarrowPlacement: ViewModifier {
    let slide: NarrowSlide
    let width: CGFloat
    let sidebar: Bool
    let open: Bool

    func body(content: Content) -> some View {
        let progress = slide.progress
        content
            .offset(x: sidebar ? (progress - 1) * width : progress * width * 0.3)
            .opacity((sidebar ? progress > 0 : progress < 1) ? 1 : 0)
            .allowsHitTesting(sidebar ? progress == 1 : progress == 0)
            .readerHidden(sidebar != open)
    }
}
#endif
