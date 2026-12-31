#if os(iOS)
import CueStore
import CueSync
import CueText
import SwiftUI

/// 一个项目的文件夹在这台设备上的样子：跟着库里那份（`FolderCopy`）走。叠着的几包都到了才换上，没到齐时照旧摆着上一次的。
@Observable
final class ProjectFolder: Identifiable {
    /// 刚改过的一份，画成一张纸要的那几行
    struct Recent: Identifiable {
        /// 一张纸上几行
        nonisolated static let rows = 10
        let file: FolderFile
        /// 画出来的那一截，从第 `first` 行起
        var version = FileVersion()
        var first = 1
        var picture: UIImage?
        var id: String { file.path }
    }

    struct Opened: Hashable {
        let path: String
        var line: Int?
    }

    let place: FolderPlace
    /// iPad 宽屏上开着的那份
    var opened: Opened?
    /// 这一块多宽
    var width: CGFloat = 0
    /// iPad 上树与开着的那份并排时，树多宽；放不下两样（代码至少留一块会话那么宽）就是 nil，那份盖在树上。
    var beside: CGFloat? {
        let left = width - WideMetrics.session
        return left < 260 ? nil : min(left, 340)
    }
    private(set) var copy: FolderCopy?
    private(set) var view: FolderView?
    private(set) var tree: FolderTree?
    private(set) var recent: [Recent] = []
    /// 另开的几处。打开这一页时最近动过的在前；看着的时候不换位置，Agent 正写着也点得准，新开的插在最前
    private(set) var branches: [FolderBranch] = []
    /// 还没到的那一包
    private(set) var awaited: String?
    private(set) var unfolded: Set<String> = []
    /// 正开着、包里没带内容的那份：报给 Mac（`FolderSight`），它就送原件
    var wanted: String?
    /// 从「刚改过」拿起来的那张：它从纸上长开，收回去也落回那张纸；从树里、搜索里点的照常推入
    var lifted: String?
    /// 到了却打不开
    private var damage: String?
    @ObservationIgnored private var packs: [String: FolderPack] = [:]

    init(place: FolderPlace) { self.place = place }

    /// 没跟上最新那一版的原因：到了却打不开、那一包没下载成，或那台 Mac 自己没读成（它会接着试）
    func trouble(_ syncing: SyncDriver) -> String? {
        if let damage { return damage }
        if let awaited, case .failed(let failure) = syncing.fileTransfers[awaited] { return failure.localizedDescription }
        return copy?.failure
    }

    /// 要他点了才再下载的那一包
    func stuck(_ syncing: SyncDriver) -> String? {
        if let awaited, case .failed = syncing.fileTransfers[awaited] { awaited } else { nil }
    }

    /// 能分享的，叫它在 Mac 上的名字（库里按内容的散列存）
    private(set) var shareable: [String: URL] = [:]
    func offer(_ file: FolderFile, original: URL?) throws {
        let place = URL.temporaryDirectory.appending(path: UUID().uuidString), named = place.appending(path: file.path.lastPart)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        if let original { try FileManager.default.copyItem(at: original, to: named) } else { try view?.body(file.path)?.write(to: named) }
        shareable[file.path] = named
    }

    func arrange() { branches = view?.branches ?? [] }

    func toggle(_ path: String) { if unfolded.remove(path) == nil { unfolded.insert(path) } }

    /// 刚改过的在树的哪儿：时间写在看得见的最里面那一行，展开一层就往里走一层。
    func touched(_ row: FolderRow) -> Date? {
        switch row.kind {
        case .branch: row.open ? nil : branches.first { $0.path == row.path }?.modified
        case .file where row.folder != nil: row.file?.modified
        case .file: recent.first { $0.id == row.path }?.file.modified
        case .folder: row.open ? nil : recent.first { $0.id.hasPrefix(row.path + "/") && $0.id.placePath == nil }?.file.modified
        }
    }

    func branch(of path: String) -> FolderBranch? { view?.branch(of: path) }

    /// 一份此刻的字，连同要标出来的几处：还新鲜的，和「刚改过」里摆着的。再早改的点开就是为了看它，不标。
    func version(of path: String) -> FileVersion? {
        guard let view, let file = view.file(path) else { return nil }
        if file.kind == .deleted { return view.text(path.homePath).map { FileVersion(text: $0, gone: true) } }
        let shows = file.isFresh || recent.contains { $0.id == path }
        return view.text(path).map { FileVersion(text: $0, changes: shows ? file.changes ?? [] : []) }
    }

    /// 几页叠着时各自都会报来，压在底下的那页读到的可能已经旧了：只收更新的。
    private func isNews(_ next: FolderCopy) -> Bool { copy.map { $0.modifiedAt < next.modifiedAt } ?? true }

    func show(_ next: FolderCopy, _ urgency: FileUrgency, _ services: AppServices) async {
        guard isNews(next) else { return }
        var packs: [String: FolderPack] = [:]
        for key in next.packs {
            if let pack = self.packs[key] { packs[key] = pack; continue }
            awaited = key
            // 没取成的由 `fileTransfers` 说，再试也在那里
            guard let file = try? await services.original(key, urgency) else { return }
            do { packs[key] = try await Self.open(file) } catch { return damage = error.localizedDescription }
        }
        do {
            let (view, tree, recent) = try await Self.stack(next, packs)
            guard !Task.isCancelled, isNews(next) else { return }
            (self.packs, awaited, copy, damage) = (packs, nil, next, nil)
            // 头一回就没读成的：只有原因，没有树
            if next.failure != nil, view.files.isEmpty { return }
            let places = Dictionary(uniqueKeysWithValues: branches.enumerated().map { ($1.path, $0) }), branches = view.branches.sorted { places[$0.path] ?? -1 < places[$1.path] ?? -1 }
            withAnimation(self.view == nil ? Motion.fade : Motion.travel) { (self.view, self.tree, self.recent, self.branches) = (view, tree, recent, branches) }
        } catch { damage = error.localizedDescription }
    }

    @concurrent private static func open(_ file: URL) async throws -> FolderPack { try FolderPack(contentsOf: file) }

    @concurrent private static func stack(_ copy: FolderCopy, _ packs: [String: FolderPack]) async throws -> (FolderView, FolderTree, [Recent]) {
        let view = FolderView(try copy.packs.compactMap { packs[$0] } + (copy.top.isEmpty ? [] : [FolderPack(copy.top)]))
        return (view, FolderTree(view), view.latest(6).map { file in
            if file.kind == .picture { return Recent(file: file, picture: view.body(file.path).flatMap(UIImage.init(data:))) }
            return Recent(file, view.text(file.path) ?? "")
        })
    }
}

extension ProjectFolder.Recent {
    /// 从最近改到的那一处起，上面多露几行；换掉一大段的，原来的只露个头，留地方给换上来的
    nonisolated init(_ file: FolderFile, _ text: String) {
        func short(_ line: some StringProtocol) -> String { String(line.prefix(400)) }
        let lines = TextMerge.lines(text), first = max(1, min(file.line ?? 1, lines.count) - (FileLook.isProse(file.path) ? 1 : 3)), end = first + Self.rows
        let changes = (file.changes ?? []).compactMap { change -> TextChange? in
            let from = max(change.line, first), to = min(change.line + change.count, end)
            guard from < end, from <= to, change.count == 0 || from < to else { return nil }
            return TextChange(line: from - first + 1, count: to - from, before: change.line < first ? [] : change.before.prefix(change.count > 0 ? 3 : Self.rows).map(short))
        }
        self.init(file: file, version: FileVersion(text: lines[(first - 1)...].prefix(Self.rows).map(short).joined(separator: "\n"), changes: changes), first: first)
    }
}

extension FolderFile {
    /// 打开时停在第几行：最近改到的那一处
    nonisolated var line: Int? { at ?? changes?.first?.line }
}

extension FileDraftKey {
    init(_ place: FolderPlace, _ path: String) { self.init(host: place.host, file: .folder(place.project, path: path)) }
}

extension UnsentFile {
    /// 画的是他改的那份：Mac 上那份没了也看得见。
    func paper(_ path: String) -> ProjectFolder.Recent {
        .init(FolderFile(path: path, kind: .text, changes: TextMerge.changes(base, text).map { TextChange(line: $0.line, count: $0.count) }), text)
    }
}

/// 树里此刻看得见的一行
struct FolderRow: Identifiable {
    enum Kind { case folder, branch, file }

    let path: String
    let name: String
    let depth: Int
    var kind = Kind.folder
    var file: FolderFile?
    /// 平铺着的：在哪个文件夹里
    var folder: String?
    var open = false
    var id: String { path }
    var gone: Bool { file?.kind == .deleted }
    /// 平铺着的说改了多少：多了几行、少了几行
    var amount: String? {
        guard folder != nil, let changes = file?.changes, !changes.isEmpty else { return nil }
        return Chat.diffLabel(added: changes.reduce(0) { $0 + $1.count }, removed: changes.reduce(0) { $0 + $1.before.count })
    }

    /// 另开的几处，点开就是改过的那几份：统共没多少，平铺着
    static func shown(_ branches: [FolderBranch], unfolded: Set<String>) -> [FolderRow] {
        branches.flatMap { branch in
            let open = unfolded.contains(branch.path)
            return [FolderRow(path: branch.path, name: branch.name, depth: 0, kind: .branch, open: open)] + (open ? branch.files.map { file in
                FolderRow(path: file.path, name: file.path.lastPart, depth: 1, kind: .file, file: file, folder: file.path.homePath.parentPath)
            } : [])
        }
    }

    static func shown(_ tree: FolderTree, unfolded: Set<String>, in folder: String = "", depth: Int = 0) -> [FolderRow] {
        let level = tree.level(folder)
        let folders = level.folders.flatMap { path in
            let open = unfolded.contains(path)
            return [FolderRow(path: path, name: String(path.dropFirst(folder.isEmpty ? 0 : folder.count + 1)), depth: depth, open: open)]
                + (open ? shown(tree, unfolded: unfolded, in: path, depth: depth + 1) : [])
        }
        return folders + level.files.map { FolderRow(path: $0.path, name: $0.path.lastPart, depth: depth, kind: .file, file: $0) }
    }
}

extension View {
    /// 项目页上先取好（`visible`），点开时就在；点开了就急着要（`needed`）。
    func followingFolder(_ folder: ProjectFolder, _ urgency: FileUrgency) -> some View { modifier(FolderFollowing(folder: folder, urgency: urgency)) }
}

private struct FolderFollowing: ViewModifier {
    let folder: ProjectFolder
    let urgency: FileUrgency
    /// 外层是读没读过，里层是有没有
    @State private var copy: FolderCopy??
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale

    private struct Showing: Equatable {
        let copy: FolderCopy??
        let failed: Bool
    }

    func body(content: Content) -> some View {
        let failed = if let key = folder.awaited, case .failed = services.syncing.fileTransfers[key] { true } else { false }
        content
            .observing(services.store, id: folder.place, into: $copy, onError: workspace.fail) { [place = folder.place] in try $0.folderCopy(place) }
            .task(id: Showing(copy: copy, failed: failed)) {
                guard !failed, let copy else { return }
                guard let copy else {
                    // 还没送来过，点开要等：画沙子的着色器趁现在编好
                    _ = FolderGrain.gather
                    return
                }
                await FileGlyph.ready(scale: scale, palette)
                await folder.show(copy, urgency, services)
                workspace.followDrafts(in: folder)
            }
    }
}

extension Workspace {
    func folder(_ place: FolderPlace) -> ProjectFolder {
        if let folder = projectFolders[place] { return folder }
        let folder = ProjectFolder(place: place)
        projectFolders[place] = folder
        return folder
    }

    func folders(of project: UUID) -> [ProjectFolder] {
        bindings(of: project).map { folder(FolderPlace(project: project, host: $0.hostID)) }
    }

    /// 文件夹在那台 Mac 上叫什么
    func folderName(_ place: FolderPlace) -> String {
        bindings(of: place.project).first { $0.hostID == place.host }?.folder ?? ""
    }

    /// 这个文件夹里他改了、还没写进 Mac 的几份
    func unsentPaths(in place: FolderPlace) -> [String] {
        services.settings.unsentKeys.compactMap { key in if key.host == place.host, case .folder(place.project, let path) = key.file { path } else { nil } }.sorted()
    }

    /// 都跟上刚到的这一版，不用等他点开：写成了的收起，点过发送的接着发；点开着的换了一处看（`current`），那一处的先备好，中间不空一帧
    func followDrafts(in folder: ProjectFolder) {
        for path in unsentPaths(in: folder.place) { readyDraft(of: path, in: folder) }
        for key in fileDrafts.keys where key.host == folder.place.host {
            guard case .folder(folder.place.project, let path) = key.file, let now = folder.view?.current(path), now != path else { continue }
            readyDraft(of: now, in: folder)
        }
    }

    func openFolder(_ place: FolderPlace) {
        folder(place).arrange()
        push(.projectFolder(place))
    }

    func openFile(_ path: String, in place: FolderPlace, line: Int? = nil, lifted: Bool = false) {
        let folder = folder(place)
        folder.lifted = lifted ? path : nil
        // 草稿先建好：页一出来就有字，不从一张白纸上长开
        readyDraft(of: path, in: folder)
        push(.projectFile(place, path, line: line))
    }

    /// 点开的那份此刻该看哪一份。从另开的目录里点开、那处已经合进来的，原地换成项目文件夹里的；手上还有没发的，留在原来那份上。
    func current(_ path: String, in folder: ProjectFolder) -> String { draft(of: path, in: folder)?.dirty == true ? path : folder.view?.current(path) ?? path }

    func readyDraft(of path: String, in folder: ProjectFolder) {
        let key = FileDraftKey(folder.place, path)
        // Mac 上没了、正文还没到，他又有没写进去的：照他改时的那一版摆着，看得到、拷得走
        guard let text = folder.view?.text(path) ?? services.settings.unsentFile(key)?.base else { return }
        _ = fileDraft(key.file, text: text, on: key.host)
    }

    /// 手机上开着的项目文件夹（`Viewer.folder`）：那台 Mac 见了就送、就跟着。
    var shownFolder: FolderSight? {
        let routes = switch navigation {
        case .narrow(let state): [state.path.last]
        case .wide(let state): state.panes.map(\.route)
        }
        return routes.lazy.compactMap { route in
            switch route {
            case .projectFolder(let place), .projectFile(let place, _, _): FolderSight(place, path: self.projectFolders[place]?.wanted)
            default: nil
            }
        }.first
    }
}
#endif
