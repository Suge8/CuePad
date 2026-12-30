#if os(iOS)
import CueStore
import SwiftUI

/// 项目的文件夹：刚改过的几张纸，底下整棵树原处展开。页头就是搜索框，文件名与正文一起搜，都在这台设备上，不等 Mac。
struct ProjectFolderScreen: View {
    let place: FolderPlace
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var query = ""
    /// 连没上屏的拼音一起：中文键盘打英文名，打到哪搜到哪
    @State private var typing = ""
    @State private var hits: [FolderHit]?
    /// 头一回正等着：到了，先看着文件夹张开，再换成里面的
    @State private var waiting = false
    /// 里面的从哪里飞出来：只有刚张开的那一下有
    @State private var mouth: CGPoint?

    var body: some View {
        let folder = workspace.folder(place), opened = opened(in: folder), beside = folder.beside
        ZStack(alignment: .leading) {
            ScrollViewReader { scroll in
                // 接着看到下一份时，树上也看得见是哪一行
                list(folder).onChange(of: opened?.path) { if let path = $1 { withAnimation(Motion.travel) { scroll.scrollTo(path) } } }
            }
                .frame(maxWidth: opened == nil ? .infinity : beside ?? .infinity)
                .readerHidden(opened != nil && beside == nil)
            if let opened { ProjectFileBody(folder: folder, path: workspace.current(opened.path, in: folder), line: opened.line) { folder.opened = $0 }.id(opened).transition(ProjectFileBody.arrival).padding(.leading, beside ?? 0) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { folder.width = $0 }
        .floatingHeader(.verbatim(workspace.folderName(place)), center: {
            search.frame(width: max(0, min(Self.field, folder.width - FloatingHeaderLayout.margin * 2 - FloatingHeaderLayout.slot)))
        }) { EmptyView() }
        .followingFolder(folder, .needed)
        .task(id: Search(words: typing, settled: typing == query, copy: folder.copy)) {
            guard let view = folder.view, !typing.trimmingCharacters(in: .whitespaces).isEmpty else { return hits = nil }
            let found = await Self.find(typing, in: view)
            // 拼音拼到一半没搜到的不算数，上一次的留着
            if !Task.isCancelled, !found.isEmpty || typing == query { hits = found }
        }
    }

    private struct Search: Equatable {
        let words: String
        /// 字都上了屏：上屏时字母不变，也要重新算一次
        let settled: Bool
        let copy: FolderCopy?
    }

    @concurrent private static func find(_ words: String, in view: FolderView) async -> [FolderHit] { view.find(words) }

    private static let field: CGFloat = 560

    private var search: some View { SearchCapsule(query: $query, typing: $typing, prompt: String(localized: "搜索「\(workspace.folderName(place))」")) }

    /// 宽屏上开着的那份；手机上它自己是一页
    private func opened(in folder: ProjectFolder) -> ProjectFolder.Opened? { workspace.layout == .wide ? folder.opened : nil }

    private func list(_ folder: ProjectFolder) -> some View {
        let macOff = workspace.isOff(place.host), tree = waiting ? nil : folder.tree
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if workspace.layout == .wide { search.padding(.bottom, Spacing.block) }
                if tree != nil { notice(folder, macOff: macOff) }
                // 搜到的与树各排各的：同一份两边都有，放在一个惰性列表里会被当成同一行
                if let hits {
                    found(hits, in: folder)
                } else if let tree {
                    browse(tree, in: folder)
                } else {
                    FolderWaiting(folder: folder, macOff: macOff, opened: unpack).transition(Motion.spatial(.offset(y: Spacing.part).combined(with: .opacity)))
                        .onAppear { waiting = true }.onDisappear { waiting = false }
                }
            }
            .padding(.horizontal, Spacing.page).padding(.bottom, Spacing.section)
        }
        .scrollDismissesKeyboard(.immediately)
        .environment(\.searchHighlight, typing)
    }

    /// 照样看得了，只是跟不上最新：那台 Mac 没开，或者没送成
    @ViewBuilder private func notice(_ folder: ProjectFolder, macOff: Bool) -> some View {
        let why = macOff ? nil : folder.trouble(services.syncing)
        if macOff || why != nil {
            HStack(spacing: Spacing.item) {
                if let why {
                    Text(verbatim: why).foregroundStyle(palette.failure)
                    if let key = folder.stuck(services.syncing) { DiscButton(title: String(localized: "重试"), icon: .retry) { services.syncing.retryFile(key) } }
                } else {
                    FileGlyph(.asleep, side: 22)
                    Text(Dotted(String(localized: "Mac 离线"), folder.copy.map { String(localized: "内容截至\(ScheduleText.moment($0.modifiedAt))") })).foregroundStyle(palette.ink2)
                }
            }
            .font(Typography.secondary)
            .padding(.bottom, Spacing.part)
        }
    }

    private func unpack(from place: CGPoint) {
        withAnimation(Motion.fade) { (waiting, mouth) = (false, Motion.reduced ? nil : place) }
        Task {
            await NextFrame.drawn()
            mouth = nil
        }
    }

    private func found(_ hits: [FolderHit], in folder: ProjectFolder) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if hits.isEmpty { EmptyState.noMatch(query).padding(.top, Spacing.section) }
            ForEach(hits) { hit in HitRow(hit: hit, branch: folder.branch(of: hit.file.path), words: typing, selected: hit.file.path == opened(in: folder)?.path) { open(hit.file.path, hit.line) } }
        }
    }

    private func browse(_ tree: FolderTree, in folder: ProjectFolder) -> some View {
        // 改了还没写进 Mac 的排在最前，免得忘
        let unsent = workspace.unsentPaths(in: place), papers = unsent.map(Paper.mine) + folder.recent.filter { !unsent.contains($0.id) }.map(Paper.recent)
        let branches = FolderRow.shown(folder.branches, unfolded: folder.unfolded), rows = FolderRow.shown(tree, unfolded: folder.unfolded)
        let order = mouth == nil ? [:] : Dictionary((branches + rows).prefix(20).enumerated().map { ($1.id, $0) }) { $1 }
        return LazyVStack(alignment: .leading, spacing: 0) {
            if !papers.isEmpty {
                RecentShelf(papers: papers, folder: folder, mouth: mouth) { open($0.id, $0.file.line, lifted: true) }
                .padding(.bottom, Spacing.part)
            }
            if !branches.isEmpty {
                ShelfTitle("尚未合并")
                lines(branches, in: folder, order)
                ShelfTitle("全部文件").padding(.top, Spacing.part)
            }
            if tree.level("").isEmpty { EmptyState(mascot: .empty, title: "文件夹是空的") {}.padding(.top, Spacing.section) }
            lines(rows, in: folder, order)
        }
    }

    private func lines(_ rows: [FolderRow], in folder: ProjectFolder, _ order: [String: Int]) -> some View {
        ForEach(rows) { row in
            TreeRow(row: row, touched: folder.touched(row), selected: row.path == opened(in: folder)?.path) {
                // 另开的目录里的，看的就是改了哪儿：停在头一处
                if let file = row.file { open(row.path, row.folder == nil ? nil : file.changes?.first?.line) } else { withAnimation(Motion.nudge) { folder.toggle(row.path) } }
            }
            .unpacked(order[row.id] ?? 0, from: mouth)
        }
    }

    private func open(_ path: String, _ line: Int? = nil, lifted: Bool = false) {
        guard workspace.layout == .wide else { return workspace.openFile(path, in: place, line: line, lifted: lifted) }
        UIApplication.shared.dropKeyboard()
        workspace.readyDraft(of: path, in: workspace.folder(place))
        workspace.folder(place).opened = .init(path: path, line: line)
    }
}

/// 没送成的原因。那台 Mac 的事它自己会接着试；下载断了的，点了再试。
struct NotSent: View {
    let why: String
    var bare = false
    var retry: (() -> Void)?

    var body: some View { EmptyState(mascot: .error, title: "无法打开", message: .verbatim(why), bare: bare) { if let retry { Button("重试", action: retry) } } }
}

// MARK: 刚改过

/// Mac 上刚变的一份，或他改了还没写进 Mac 的一份
private enum Paper: Identifiable {
    case recent(ProjectFolder.Recent)
    case mine(String)

    var id: String {
        switch self {
        case .recent(let recent): recent.id
        case .mine(let path): path
        }
    }
}

private struct ShelfTitle: View {
    let title: LocalizedStringResource
    @Environment(\.palette) private var palette

    init(_ title: LocalizedStringResource) { self.title = title }

    var body: some View { Text(title).font(Typography.secondaryBold).foregroundStyle(palette.ink2) }
}

private struct RecentShelf: View {
    let papers: [Paper]
    let folder: ProjectFolder
    let mouth: CGPoint?
    let open: (ProjectFolder.Recent) -> Void
    /// 停在哪一张：换了次序它也不动
    @State private var shown: String?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            ShelfTitle("刚改过")
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Spacing.group) {
                    ForEach(Array(papers.enumerated()), id: \.element.id) { order, paper in
                        RecentPaper(paper: paper, folder: folder) {
                            shown = paper.id
                            open($0)
                        }
                            .containerRelativeFrame(.horizontal) { width, _ in min(width * RecentPaper.part, RecentPaper.widest) }
                            .unpacked(order, from: mouth, flies: true).zIndex(Double(-order))
                            .contextMenu {
                                if case .mine(let path) = paper {
                                    Button(LocalizedStringResource("放弃改动", table: "Menu"), icon: .undo, role: .destructive) { workspace.draft(of: path, in: folder)?.discard() }
                                }
                            }
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, Spacing.tight)
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $shown)
            .onChange(of: papers.first?.id) { front, new in if shown == nil || shown == front { withAnimation(Motion.travel) { shown = new } } }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, Spacing.page, for: .scrollContent)
            .padding(.horizontal, -Spacing.page)
        }
    }
}

/// 点开以后那一页缩小一圈（`FileLook`），从改过的那几行起，不点开也读得了；图片就是那张图。
private struct RecentPaper: View {
    let paper: Paper
    let folder: ProjectFolder
    let open: (ProjectFolder.Recent) -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.zoomNamespace) private var zoom
    /// 占这一屏的几成宽，露出下一张的边
    static let part: CGFloat = 0.8, widest: CGFloat = 320
    private static let scale: CGFloat = 0.85, prose: CGFloat = 0.65, inset = Spacing.group
    private static let height = CGFloat(ProjectFolder.Recent.rows) * Typography.sourceLineHeight * scale + 2 * inset

    var body: some View { if let (recent, mine) = shown { sheet(recent, mine) } }

    /// 他改的那份照此刻的字画，边打边变；后一样是它到哪一步了
    private var shown: (ProjectFolder.Recent, mine: String?)? {
        switch paper {
        case .recent(let recent): (recent, nil)
        case .mine(let path):
            workspace.services.settings.unsentFile(FileDraftKey(folder.place, path)).map {
                ($0.paper(path), workspace.draft(of: path, in: folder)?.shownState ?? String(localized: "有未发送改动"))
            }
        }
    }

    private func sheet(_ recent: ProjectFolder.Recent, _ mine: String?) -> some View {
        let branch = folder.branch(of: recent.file.path), home = recent.file.path.homePath.parentPath
        return Button { open(recent) } label: {
            VStack(alignment: .leading, spacing: Spacing.group) {
                page(recent, mine == nil ? .sent : .unsent)
                    .frame(maxWidth: .infinity).frame(height: Self.height)
                    .background(palette.paperLit)
                    .clipShape(.rect(cornerRadius: Radius.card))
                    .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(palette.hair))
                    .elevation(.hover)
                    .zoomSource(recent.id, in: zoom)
                    .readerHidden(true)
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    FileName(recent.file.path.lastPart).font(Typography.body)
                    HStack(spacing: Spacing.tight) {
                        if let branch {
                            BranchName(branch)
                            Dot()
                        } else if !home.isEmpty {
                            Text(verbatim: home).lineLimit(1).truncationMode(.head)
                            Dot()
                        }
                        if let mine { Text(verbatim: mine).foregroundStyle(palette.signature) } else { LiveText(style: SessionClock.ago(recent.file.modified).live(.list)) }
                    }
                    .font(Typography.meta).foregroundStyle(palette.ink3)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.card))
    }

    @ViewBuilder private func page(_ recent: ProjectFolder.Recent, _ mark: FileLook.Mark) -> some View {
        if let picture = recent.picture {
            Image(uiImage: picture).resizable().scaledToFit().padding(Self.inset)
        } else {
            let look = FileLook(recent.file.path, palette, type), scale = look.isProse ? Self.prose : Self.scale
            Canvas { context, size in
                context.withCGContext { canvas in
                    UIGraphicsPushContext(canvas)
                    defer { UIGraphicsPopContext() }
                    canvas.translateBy(x: 0, y: Self.inset)
                    canvas.scaleBy(x: scale, y: scale)
                    look.draw(recent.version, from: recent.first, mark, in: CGSize(width: size.width / scale, height: (size.height - 2 * Self.inset) / scale))
                }
            }
            // 代码的一行正好排满；文稿的行高不一，最底下那一行淡出去
            .mask { LinearGradient(stops: [.init(color: .black, location: look.isProse ? 0.7 : 1), .init(color: look.isProse ? .clear : .black, location: 1)], startPoint: .top, endPoint: .bottom) }
        }
    }
}
#endif
