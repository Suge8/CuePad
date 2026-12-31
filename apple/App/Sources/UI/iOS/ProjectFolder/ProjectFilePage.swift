#if os(iOS)
import CueStore
import SwiftUI

struct ProjectFilePage: View {
    let place: FolderPlace
    let path: String
    var line: Int?
    /// 在这一页上接着看到了哪一份
    @State private var reached: ProjectFolder.Opened?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let folder = workspace.folder(place), opened = reached ?? .init(path: path, line: line), path = workspace.current(opened.path, in: folder)
        ZStack { ProjectFileBody(folder: folder, path: path, line: opened.line) { reached = $0 }.id(opened).transition(ProjectFileBody.arrival) }
            .floatingHeader(.verbatim(path.lastPart), detail: folder.detail(of: path, in: workspace)) { FileTool(folder: folder, path: path) }
            .followingFolder(folder, .needed)
    }
}

/// iPad 宽屏上项目文件夹那一块的栏头。开着的那份排在树右边时，它的名牌也在它那一列顶上；盖在树上时接在「文件夹」后面，点「文件夹」把它收起。
struct ProjectFolderHead: View {
    let place: FolderPlace
    let handle: WideNavigation.Pane
    let close: (() -> Void)?
    @Environment(Workspace.self) private var workspace
    @Environment(\.headInset) private var inset

    var body: some View {
        let folder = workspace.folder(place), name = String(localized: "文件夹"), shut = { folder.opened = nil }
        let tree = PaneTitle(crumb: .init(workspace.catalog?.project(place.project), in: workspace), title: name, handle: handle, close: close)
        let path = folder.opened.map { workspace.current($0.path, in: folder) }
        if let path, let beside = folder.beside {
            HStack(spacing: 0) {
                tree.frame(width: max(0, beside + Spacing.item - inset.leading), alignment: .leading)
                FileTitle(folder: folder, path: path, close: shut)
            }
        } else if let path {
            FileTitle(folder: folder, path: path, crumb: .init(title: name, action: shut), handle: handle, close: close)
        } else {
            tree
        }
    }
}

private struct FileTitle: View {
    let folder: ProjectFolder
    let path: String
    var crumb: PaneCrumb?
    var handle: WideNavigation.Pane?
    let close: (() -> Void)?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        PaneTitle(crumb: crumb, title: path.lastPart, handle: handle, close: close, marks: {
            Group {
                if let state = folder.gone(path) ? String(localized: "文件已不在 Mac 上") : workspace.draft(of: path, in: folder)?.shownState {
                    Text(verbatim: state).lineLimit(1)
                } else if let branch = folder.branch(of: path) {
                    HStack(spacing: Spacing.tight) {
                        if folder.deleted(path) {
                            Text("已删除")
                            Dot()
                        }
                        CappedWidth(cap: 200) { BranchName(branch) }
                    }
                }
            }
            .font(Typography.toolbarSubtitle).foregroundStyle(palette.ink3).padding(.trailing, PaneCell.pad)
        }, tools: { FileTool(folder: folder, path: path) })
    }
}

/// 改得了的：有要发的，发送钮才出来。看的那些，原件到了能分享。
private struct FileTool: View {
    let folder: ProjectFolder
    let path: String
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if folder.view?.file(path)?.kind == .text {
            let draft = workspace.draft(of: path, in: folder), phase = draft?.sendPhase
            ZStack {
                if let phase {
                    Button { if let draft { Task { await draft.send() } } } label: { SendGlyph(phase) }
                        .accessibilityLabel("发往 Mac").disabled(phase != .ready)
                        .transition(Motion.pop)
                }
            }
            .animation(Motion.nudge ?? Motion.fade, value: phase == nil)
            .sensoryFeedback(.success, trigger: draft?.state) { $1 == .saved }
        } else if let file = folder.shareable[path] {
            ShareLink(item: file) { Label("分享", icon: .share) }
        }
    }
}

extension ProjectFolder {
    /// 打开着的时候，Mac 上那份删了、改了名
    fileprivate func gone(_ path: String) -> Bool { view.map { $0.file(path) == nil } ?? false }

    /// 在另开的那一处删掉了，项目文件夹里还有
    fileprivate func deleted(_ path: String) -> Bool { view?.file(path)?.kind == .deleted }

    fileprivate func detail(of path: String, in workspace: Workspace) -> Dotted {
        if gone(path) { return Dotted(String(localized: "文件已不在 Mac 上")) }
        if let state = workspace.draft(of: path, in: self)?.shownState { return Dotted(state) }
        return Dotted(deleted(path) ? String(localized: "已删除") : nil, branch(of: path)?.name, path.homePath.parentPath).nonEmpty ?? Dotted(workspace.folderName(place))
    }
}

extension FileDraft {
    /// 没有要发的就不摆；发出去飞走，那台 Mac 没开就等它，写好了落成一个勾。
    fileprivate var sendPhase: SendGlyph.Phase? {
        switch state {
        case .idle, .failed: unsent ? .ready : nil
        case .saving: awaitsMac ? .away(remoteOff: false) : .sending
        case .saved: .save(enabled: false)
        case .conflict, .followed: nil
        }
    }
}

extension Workspace {
    func draft(of path: String, in folder: ProjectFolder) -> FileDraft? {
        fileDrafts[FileDraftKey(folder.place, path)]
    }
}

/// 文件夹里的一份：代码、Markdown 当场就能改，图片、PDF、影音先铺小图、原件到了原位变清晰。
/// 改了怎么存、和 Mac 上的撞了怎么办，同规则那一页（`FileDraft`）。
struct ProjectFileBody: View {
    let folder: ProjectFolder
    let path: String
    let line: Int?
    /// 这一份看到底了，接着看同一处的下一份
    let reach: (ProjectFolder.Opened) -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var handle = FileTextHandle()

    /// 下一份从底下接上来
    static var arrival: AnyTransition { Motion.spatial(.push(from: .bottom)) }

    var body: some View {
        let file = folder.view?.file(path), draft = workspace.draft(of: path, in: folder), dirty = draft?.dirty == true, next = next
        // 那一处删掉了的，看得到原来的字；手上有没发的，还是他那份
        let version = folder.version(of: path).flatMap { $0.gone && dirty ? nil : $0 } ?? (dirty || file?.isComing == true ? draft.map { FileVersion(text: $0.base) } : nil)
        // 不用 Group：草稿还没建时里面是空的，挂在空的上面的 onChange 不跑，草稿也就永远建不出来
        ZStack {
            if let version, version.gone || draft != nil {
                editor(version.gone ? nil : draft, version)
            } else if let file, file.kind != .text || file.isComing {
                FileOriginal(folder: folder, file: file.kind == .deleted ? folder.view?.file(path.homePath) ?? file : file)
            } else if folder.gone(path) {
                EmptyState(mascot: .search, title: "文件已不在 Mac 上", bare: true) {}
            } else if file == nil {
                Spinner(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.paper.ignoresSafeArea())
        .overlay(alignment: .bottomTrailing) {
            if !handle.focused, handle.more || next != nil {
                Button { if handle.more { handle.next() } else if let next { open(next) } } label: { Label("下一处", icon: .toLatest) }
                    .buttonStyle(ControlButtonStyle(kind: .glass)).padding(.horizontal, Spacing.page).padding(.bottom, Spacing.item)
                    .transition(Motion.pop)
            }
        }
        .animation(Motion.nudge ?? Motion.fade, value: handle.more || next != nil)
        .onChange(of: file, initial: true) { workspace.readyDraft(of: path, in: folder) }
    }

    /// 另开的同一处里，排在它后面的那一份
    private var next: FolderFile? {
        folder.branch(of: path).flatMap { branch in branch.files.firstIndex { $0.path == path }.flatMap { branch.files.dropFirst($0 + 1).first } }
    }

    private func open(_ next: FolderFile) {
        workspace.readyDraft(of: next.path, in: folder)
        withAnimation(Motion.travel ?? Motion.fade) { reach(.init(path: next.path, line: next.changes?.first?.line)) }
    }

    private func editor(_ draft: FileDraft?, _ version: FileVersion) -> some View {
        GeometryReader { proxy in
            FileEditor(name: path, draft: draft, base: draft?.base ?? version.text, version: version, start: line, covered: proxy.safeAreaInsets, handle: handle)
                .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
        .fadesAtPageEnds()
        .overlay(alignment: .bottom) { if handle.focused, !FileLook.isProse(path) { CodeKeys(handle: handle) } }
        // 浮在正文上面：把正文往下顶的话，挑完它收起来，正看着的那几行就跳走了
        .overlay(alignment: .top) {
            if let draft, draft.conflicted {
                ConflictBar(draft: draft).padding(.horizontal, Spacing.group).padding(.top, Spacing.tight).padding(.bottom, Spacing.group)
                    .glass(in: .rect(cornerRadius: Radius.sheet), depth: .thick)
                    .padding(.horizontal, Spacing.item).padding(.top, Spacing.item)
            }
        }
    }
}

/// 包里没带内容的：开着就等 Mac 把原件送来，大的先问一声。图先铺小图，一直铺到原件画出来；系统也看不了的，到了只能分享，还是这一页。
private struct FileOriginal: View {
    /// 不超过这么大的，打开就取，不先问
    private static let unasked = 20 << 20
    let folder: ProjectFolder
    let file: FolderFile
    @State private var url: URL?
    @State private var small: Thumbs.Drawn?
    @State private var sources = PreviewSources()
    @State private var insets = EdgeInsets()
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        let key = folder.copy?.original(of: file)?.key, shows = PreviewKind(fileName: file.path) != nil
        ZStack {
            if shows, let key, let preview = PreviewItem(attachment: DraftFile(key: key, name: file.path.lastPart)) {
                PreviewContent(preview: preview, file: $url)
                    .environment(\.previewInsets, insets)
                    .environment(\.previewLook, PreviewLook(sources: sources, key: PreviewZoomKey(group: file.path, preview: preview.id), thumb: small))
            }
            if url == nil || !shows {
                ZStack { waiting(key) }.frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.desk.ignoresSafeArea())
                    .original(of: key ?? "", shows || key == nil ? nil : .needed, into: $url)
            }
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets = $0 }
        .onChange(of: file, initial: true) {
            small = file.kind == .picture ? folder.view?.body(file.path).flatMap(UIImage.init(data:))?.cgImage.map { Thumbs.Drawn(image: $0, size: CGSize(width: $0.width, height: $0.height)) } : nil
        }
        .onChange(of: !file.isWhole && [.picture, .other].contains(file.kind) && file.bytes <= Self.unasked, initial: true) { if $1 { folder.wanted = file.path } }
        .onDisappear { if folder.wanted == file.path { folder.wanted = nil } }
        .onChange(of: url, initial: true) {
            guard url != nil || file.isWhole else { return }
            do { try folder.offer(file, original: url) } catch { workspace.fail(error) }
        }
    }

    @ViewBuilder private func waiting(_ key: String?) -> some View {
        if let key, case .failed(let failure) = services.syncing.fileTransfers[key] {
            NotSent(why: failure.localizedDescription, bare: true) { services.syncing.retryFile(key) }
        } else if let failure = folder.copy?.original(of: file)?.failure {
            NotSent(why: failure, bare: true)
        } else {
            if let small {
                let tiny = small.size.width < 128
                Image(decorative: small.image, scale: 1).resizable().interpolation(tiny ? .none : .high).scaledToFit().frame(maxWidth: tiny ? small.size.width * 3 : .infinity)
            }
            if !file.isWhole {
                VStack(spacing: Spacing.block) {
                    if small == nil { FileGlyph(file: file.path.lastPart, side: 80) } else { Spacer() }
                    caption(key)
                }
                .padding(Spacing.page)
            }
        }
    }

    /// 压在小图上的垫一层暗底，什么图上都看得清；图已经在那儿了，自己在取的就不写多大。
    @ViewBuilder private func caption(_ key: String?) -> some View {
        let trouble = key.flatMap { FileStatus.trouble($0, services.syncing) }, fetching = url == nil && (key != nil || folder.wanted == file.path || file.isComing)
        let ink = small == nil ? palette.ink2 : palette.onMedia, ground = small == nil ? Color.clear : palette.mediaScrim
        let line = file.kind == .secret ? String(localized: "这是私钥，只留在 Mac 上") : trouble ?? (small != nil && fetching ? nil : file.bytes.formatted(.byteCount(style: .file)))
        if let line {
            Text(verbatim: line).font(Typography.secondary).foregroundStyle(ink)
                .padding(.horizontal, Spacing.group).padding(.vertical, Spacing.item).background(ground, in: .capsule)
        }
        // 这一行一直占着：下好了，记号与大小不往下掉
        ZStack {
            if fetching {
                Spinner(.small, on: ink, done: services.syncing.progress(of: key)).padding(Spacing.item).background(ground, in: .circle).opacity(trouble == nil ? 1 : 0)
            } else if url == nil, file.kind != .secret {
                Button("从 Mac 下载") { folder.wanted = file.path }.buttonStyle(ControlButtonStyle(kind: .primary))
            }
        }
        .frame(height: ControlMetrics.height)
    }
}
#endif
