#if os(iOS)
import CueStore
import SwiftUI

struct IOSRoot: View {
    let services: AppServices
    /// 本窗口的工作区：出现时建（`onAppear` 在第一帧之前做完，第一帧照样是建好的样子），不在 init 里建：init 在上一层的 body 里跑，
    /// 建它时读到的（Cue 的现状、说话的时钟）会被记成上一层的依赖，它们一变上一层就重算、再白建一个工作区（当场读一遍资料库），
    /// 连带整个窗口的根与导航栈重建——Cue 一动一帧里就重建好几遍。
    @State private var workspace: Workspace?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Namespace private var zoom

    var body: some View {
        if let workspace {
            window(workspace)
        } else {
            Color.clear.onAppear { workspace = Workspace(services: services) }
        }
    }

    private func window(_ workspace: Workspace) -> some View {
        @Bindable var workspace = workspace
        return CatalogGate {
            Group {
                if sizeClass == .regular { SplitRoot() } else { NarrowRoot().background { RootShortcuts() } }
            }
            .previewPresenter($workspace.preview, reply: nil)
            .overlay {
                FloatingInput(isPresented: workspace.newSession != nil, close: { workspace.newSession = nil }) {
                    if let start = workspace.newSession { NewSessionInput(start: start).id(start.id) }
                }
            }
            .overlay {
                FloatingInput(isPresented: workspace.newTask != nil, close: { workspace.newTask = nil }) {
                    if let start = workspace.newTask { NewTaskInput(start: start).id(start.id) }
                }
            }
            .overlay {
                FloatingInput(isPresented: workspace.line.ask != nil, close: { workspace.line.ask = nil }) {
                    if let ask = workspace.line.ask { LineInput(ask).id(ask.id) }
                }
            }
            .overlay {
                FloatingInput(isPresented: workspace.outbox != nil, close: { workspace.outbox = nil; workspace.declineDrop() }) {
                    if let outbox = workspace.outbox { HandOffInput(outbox: outbox).id(outbox.id) }
                }
            }
            .sheet(item: $workspace.projectForm) { ProjectFormSheet($0) }
            .overlay { TaskBubbleSlot() }
            .overlay { CardMoreSlot() }
            .overlay { Prewarm() }
            .sessionAsks(workspace)
        }
        .watchesTouches { [workspace] in workspace.pressed(at: $0) }
        .measuresStatusBar()
        .overlay { StatusBarBlur() }
        .overlay(alignment: .top) { if sizeClass != .regular { NoticeBanner() } }
        .modifier(CueRelayStage(workspace: workspace))
        .modifier(ChangeFeel())
        .environment(\.zoomNamespace, zoom)
        .followsUndo(workspace)
        .panelHost()
        .environment(workspace)
        .environment(workspace.services)
        .onChange(of: sizeClass, initial: true) { workspace.setLayout(sizeClass == .regular ? .wide : .narrow) }
        .task { await workspace.follow() }
        .modifier(SessionViewing(keeper: workspace.services.viewer, workspace: workspace))
        .debugScene(workspace)
    }
}

/// 手机上滚到底栏那里的内容淡进页底
private struct PageFloor: View {
    let bar: NarrowBar
    /// 页把自己的画铺到了底栏后面，不盖
    let pictured: Bool
    let color: Color

    var body: some View {
        Group { if bar.up, !pictured { NarrowFloor(color: color).transition(.opacity) } }.animation(Motion.fade, value: pictured)
    }
}

struct RouteView: View {
    let route: Route
    var column = Workspace.Column.main
    @Environment(\.zoomNamespace) private var zoom
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.headerHost) private var host
    @Environment(\.narrowBar) private var bar
    @Environment(Workspace.self) private var workspace
    @State private var picture = PagePicture()

    var body: some View {
        // 页顶由系统滚动边缘效果隔开正文；底部仍透过回复框，状态栏模糊由窗口负责。
        // 系统分组列表默认顶边清掉，第一行只按栏头安全区与 contentGap 让位。
        page.contentMargins(.top, 0, for: .scrollContent)
            .safeAreaPadding(.top, host == .navigationBar ? Bars.contentGap : 0)
            // 手机底栏浮在每一页上，回复框、列表的末尾都停在它上方；滚到这里的内容淡进页底（`NarrowFloor`；对话的页自己淡，`FloatingReply`）
            .background { if bar != nil { NarrowBarRoom() } }
            .scrollEdgeEffectHidden(picture.contains(.top), for: .top)
            .overlay(alignment: .bottom) {
                if let bar, !hasReply { PageFloor(bar: bar, pictured: picture.contains(.floor), color: background) }
            }
            .onPreferenceChange(PagePictured.self) {
                picture = $0
                workspace.pictures[route] = $0
            }
            .onDisappear { workspace.pictures[route] = nil }
            .onAppear { workspace.pictures[route] = picture }
            .containerBackground(background, for: .navigation)
            .navigationBarTitleDisplayMode(.inline)
            .scrollEdgeEffectHidden(true, for: .bottom)
            .scrollEdgeEffectStyle(.soft, for: .top)
            // 导航栈里的页自己跟着键盘让位（UIKit 给的安全区，不经外层），菜单开着时在这里锁住
            .modifier(KeyboardHold())
    }

    /// 这一页是对话加回复框（`FloatingReply`）。
    private var hasReply: Bool {
        switch route {
        case .cue, .session: true
        default: false
        }
    }

    private var background: Color {
        route.isCard && sizeClass != .regular ? palette.paper : palette.desk
    }

    @ViewBuilder private var page: some View {
        switch route {
        case .shelf: ShelfScreen()
        case .project(let id): ProjectScreen(projectID: id)
        case .folder(let id): FolderPage(folderID: id).zoomed(from: id, in: zoom)
        case .archive: ArchiveWall().floatingHeader("归档")
        case .trash: if workspace.layout == .wide { TrashPage().floatingHeader("回收站") } else { TrashScreen() }
        case .settings: SettingsPage()
        case .conflicts: ConflictsScreen()
        case .progress: ProgressScreen()
        case .lane(let lane): LanePage(column: lane)
        case .cue: CuePage()
        case .search: SearchScreen()
        case .library: LibraryScreen()
        case .libraryFile(let file): LibraryFileScreen(file: file)
        case .projectFolder(let place): ProjectFolderScreen(place: place)
        case .projectFile(let place, let path, let line): ProjectFilePage(place: place, path: path, line: line).zoomed(from: path, in: workspace.folder(place).lifted == path ? zoom : nil)
        case .session(let route): SessionPage(route, column: column)
        case .card(let id): CardEditorScreen(cardID: id).zoomed(from: id, in: zoom)
        }
    }
}

struct RootShortcuts: View {
    var focus: WideFocus?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        ZStack {
            Button("搜索") { workspace.openSearch() }.keyboardShortcut("k")
            Button("搜索") { workspace.openSearch() }.keyboardShortcut("f")
            // 搜索框没有焦点时 Esc 退出搜索（有焦点时第一下 Esc 由系统收起输入）
            if workspace.searching || workspace.onSearchPage {
                Button("退出搜索") { workspace.closeSearch() }.keyboardShortcut(.escape, modifiers: [])
            }
            Button("添加灵感") { workspace.newCard() }.keyboardShortcut("n")
            Button("对 Cue 说") { workspace.speakToCue() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("设置") { workspace.select(.settings) }.keyboardShortcut(",")
            Button("进展") { workspace.show(.progress) }.keyboardShortcut("t", modifiers: [.command, .shift])
            // 同 Mac 的菜单（`MainMenu`）；外接键盘上焦点在哪一块看不出，对着最左那块的会话
            Button("上一个会话") { workspace.stepSession(by: -1, focused: nil) }.keyboardShortcut("{")
            Button("下一个会话") { workspace.stepSession(by: 1, focused: nil) }.keyboardShortcut("}")
            Button("下一个等你的会话") { workspace.showNextWaiting(focused: nil) }.keyboardShortcut("'")
            // 走光标所在那处的对话：在对 Cue 打字时按，动的是 Cue 那边
            ForEach([ChatStep.previous, .latest], id: \.self) { step in
                Button(step.title) { workspace.stepChat(step, focused: focus?.current) }.keyboardShortcut(step.key, modifiers: [.command, .option])
            }
            Button("停止本轮") { workspace.interrupt(focused: nil) }.keyboardShortcut(".")
            ForEach(Array(1...9).prefix(workspace.catalog?.projects.count ?? 0), id: \.self) { number in
                Button("项目 \(number)") { workspace.showProject(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")))
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .readerHidden(true)
    }
}
#endif
