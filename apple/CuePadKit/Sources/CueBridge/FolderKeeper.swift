#if os(macOS)
import CueStore
import Foundation
import os

/// 他在手机上打开过的文件夹，照原样送到手机（`FolderCopy`），只有它写。手机不发请求，只报自己正看着哪个、哪一份（`FolderSight`）；
/// 没对成的原因也写在那份里，修好了下一遍自己消掉。
/// 什么时候对一遍见 `FolderCue`。不盯文件：系统的文件通知实测中位晚 3 秒、忙时晚几分钟（`FileFollower`），而每份的大小与改动时刻看一遍只要几毫秒，
/// 不一样的才读。所以手机上开着时干脆隔半秒对一遍，谁改的都跟得上。
public actor FolderKeeper {
    enum Failure: ShownError, Equatable {
        case missing(String)
        case tooBig
        case privateKey
        case noGit
        case git(String)

        var shown: String.LocalizationValue {
            switch self {
            case .missing(let name): "文件夹「\(name)」不存在"
            case .tooBig: "文件夹太大，请绑定里面的某个文件夹"
            case .privateKey: "这是私钥，只留在 Mac 上"
            case .noGit: "这台 Mac 上没有 git，无法判断哪些文件不该离开它"
            case .git(let reason): "无法读取文件列表：\(reason)"
            }
        }
    }

    private static let log = Logger(subsystem: AppIdentity.id, category: "folders")
    /// 记录里那一层多大就落成附件
    private static let topLimit = 128 << 10
    /// 一次变了不止这么多（多半是头一回），落成附件要传几秒：名字和最近改的这么多先走，手机马上看得到有什么，小项目一趟就齐
    static let ahead = 384 << 10

    private struct Known {
        let root: String
        var copy: FolderCopy
        var packs: [FolderPack]
        var view: FolderView
        /// 时刻变了、内容没变的：记着，不反复读
        var same: [String: Stamp] = [:]
        var seen: Seen?
        var worktrees = Worktrees()
        var branches: [Branch] = []
    }

    private let store: CueStore
    private let host: String
    private var known: [UUID: Known] = [:]
    private var turn: Task<Void, any Error>?

    public init(store: CueStore, host: String) {
        self.store = store
        self.host = host
    }

    public func keep() async throws {
        var last: [UUID: FolderCue] = [:], watching: Task<Void, Never>?
        defer { watching?.cancel() }
        for try await cues in store.observe({ [host] in try $0.folderCues(host: host) }) {
            watching?.cancel()
            for (project, cue) in cues where last[project] != cue { try? await refresh(project, wanted: cue.wanted) }
            try await store.dropUnboundFolders(host: host)
            last = cues
            let viewed = cues.filter { $0.value.viewed != nil }
            // 没人看着的不占内存：下一遍从送出去的那份接着对
            known = known.filter { viewed[$0.key] != nil }
            watching = viewed.isEmpty ? nil : Task { await watch(viewed) }
        }
    }

    /// 手机上开着的，隔半秒对一遍，平均最多占一成的时间：花了多久就欠下十倍的歇，偶尔重一遍（问 git）先欠着，欠多了才隔得久。
    /// 十分钟没动静的算放下了（App 被系统收走时来不及报）。
    private func watch(_ viewed: [UUID: FolderCue]) async {
        var owed = Duration.zero, turn = 0
        while !Task.isCancelled {
            let here = viewed.filter { $0.value.viewed!.timeIntervalSinceNow > -600 }, rest = max(.milliseconds(500), owed - .seconds(5))
            guard !here.isEmpty, (try? await Task.sleep(for: rest)) != nil else { return }
            let took = await ContinuousClock().measure { for (project, cue) in here { try? await refresh(project, wanted: cue.wanted, turn: turn) } }
            owed = max(.zero, owed - rest) + took * 10
            turn += 1
        }
    }

    /// 照此刻的文件送一遍，没变就不写；`wanted` 是手机等着原件的那几份，`turn` 见 `look(at:_:beside:turn:)`。
    /// 没对成就把原因送过去，再抛出。一遍写下了才轮到下一遍。
    public func refresh(_ project: UUID, wanted: Set<String> = [], turn round: Int? = nil) async throws {
        let before = turn
        let mine = Task(priority: .utility) {
            _ = await before?.result
            do { try await look(project, wanted, round) } catch where !Task.isCancelled {
                if let noted = try await store.noteFolder(FolderPlace(project: project, host: host), failure: error.localizedDescription) {
                    known[project]?.copy = noted
                    Self.log.error("文件夹没送成：\(error.localizedDescription, privacy: .public)")
                }
                throw error
            }
        }
        turn = mine
        try await mine.value
    }

    private func look(_ project: UUID, _ wanted: Set<String>, _ round: Int?) async throws {
        guard let directory = try await store.projectDirectories()[project] else { throw AgentLibraryError.noFolder }
        let began = ContinuousClock.now, root = URL(filePath: directory, directoryHint: .isDirectory).realPath
        var now = try await known(project, at: root)
        let last = now.copy, seen = try await Self.see(root, now.seen)
        if seen.asked != now.seen?.asked {
            do { now.worktrees = try await Self.worktrees(of: root, now.view) { [store] in try await store.sessionTitle(in: $0) } } catch {
                Self.log.error("另开的目录没认全，照上一遍的：\(error.localizedDescription, privacy: .public)")
            }
        }
        let branches = await Self.look(at: now.worktrees, now.branches, beside: root, turn: round)
        let unchanged = seen.same(as: now.seen) && branches.elementsEqual(now.branches) { $0.same(as: $1) }
        (now.seen, now.branches) = (seen, branches)
        now.copy.failure = nil
        if unchanged, now.copy == last, wanted.allSatisfy({ path in last.originals.contains { $0.path == path && $0.key != nil } }) { return known[project] = now }
        let view = now.view, found = branches.reduce(into: seen.found) { $0.merge($1.found) { $1 } }
        let names = branches.filter { !$0.found.isEmpty }.map { (file: FolderFile(path: $0.place.path, kind: .branch), body: Data($0.place.name.utf8)) }
        let changed = found.filter { path, stamp in view.file(path).map { !stamp.matches($0) || $0.isComing } ?? true && now.same[path] != stamp }
        let named = Set(names.map(\.file.path))
        var news = view.everything.filter { found[$0.path] == nil && !named.contains($0.path) }.map { (file: FolderFile(path: $0.path, kind: .gone), body: Data()) }
        let gone = news.count
        news += names.filter { view.body($0.file.path) != $0.body }
        now.same = now.same.filter { found[$0.key] != nil }
        let before = try now.copy.top.isEmpty ? [:] : FolderPack(now.copy.top).byPath
        if changed.values.reduce(0, { $0 + $1.size }) > Self.ahead {
            var first = now.copy
            first.top = try FolderPack.build(Array(await (Self.glance(changed, in: root) + names).reduce(into: before) { $0[$1.file.path] = $1 }.values))
            // 几万份的光名字就过了一条记录的上限
            if first.top.count > Table.recordLimit { (first.packs, first.top) = (first.packs + [try attach(first.top)], Data()) }
            _ = try await store.recordFolder(first)
        }
        for (file, body) in await Self.read(changed, in: root, all: found, over: view) {
            if let old = view.file(file.path), old.kind == file.kind, file.kind == .text, found[file.path]?.lines == nil || old.lines == file.lines, view.body(file.path) == body {
                now.same[file.path] = found[file.path]
            } else {
                news.append((file, body))
            }
        }
        for path in wanted { if let stamp = found[path] { sendOriginal(path, stamp, in: root, &now.copy) } }
        if !news.isEmpty {
            now.copy.top = try FolderPack.build(Array(news.reduce(into: before) { $0[$1.file.path] = $1 }.values))
            if now.copy.top.count > Self.topLimit { try await fold(&now, found, names, in: root) }
            now.view = try FolderView(now.packs + (now.copy.top.isEmpty ? [] : [FolderPack(now.copy.top)]))
        }
        if now.copy == last, last.modifiedAt != .distantPast { return known[project] = now }
        now.copy = try await store.recordFolder(now.copy)
        known[project] = now
        Self.log.notice(
            "文件夹送出：变 \(news.count - gone) 份、少 \(gone) 份，记录里 \(now.copy.top.count) 字节、\(now.copy.packs.count) 包，用时 \(began.duration(to: .now), privacy: .public)")
    }

    /// 重开之后接着上次送出去的那份对，不从头送；包在本机找不着了才从头。
    private func known(_ project: UUID, at root: URL) async throws -> Known {
        if let known = known[project], known.root == root.path { return known }
        let place = FolderPlace(project: project, host: host)
        if let copy = try await store.folderCopy(place) {
            let files = copy.packs.compactMap(store.files.fileURL)
            if files.count == copy.packs.count, let packs = try? files.map(FolderPack.init(contentsOf:)), let top = try? copy.top.isEmpty ? [] : [FolderPack(copy.top)] {
                let known = Known(root: root.path, copy: copy, packs: packs, view: FolderView(packs + top))
                self.known[project] = known
                return known
            }
        }
        return Known(root: root.path, copy: FolderCopy(place), packs: [], view: FolderView([]))
    }

    /// 记录里那一层攒大了，落成附件：底包留着，底包以后改的并成一包；这一包过了底包的一半，才连底包一起重打。所以最多两包。
    private func fold(_ now: inout Known, _ found: [String: Stamp], _ names: [(file: FolderFile, body: Data)], in root: URL) async throws {
        let base = now.packs.first, above = try now.packs.dropFirst() + [FolderPack(now.copy.top)]
        let whole = base.map { above.reduce(0) { $0 + $1.byteCount } > $0.byteCount / 2 } ?? false
        let next = whole ? try await FolderPack.build(Self.read(found, in: root, all: found, over: FolderView(now.packs + above.suffix(1))) + names)
            : above.count == 1 ? now.copy.top : try FolderPack.build(Array(above.reduce(into: [:]) { $0.merge($1.byPath) { $1 } }.values))
        let kept = whole ? 0 : min(1, now.packs.count)
        let key = try attach(next)
        now.copy.packs = now.copy.packs.prefix(kept) + [key]
        // 从落下的附件读，正文不占着内存
        now.packs = try now.packs.prefix(kept) + [store.files.fileURL(for: key).map(FolderPack.init(contentsOf:)) ?? FolderPack(next)]
        now.copy.top = Data()
    }

    private func attach(_ pack: Data) throws -> String {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(FolderPack.format)")
        defer { try? FileManager.default.removeItem(at: file) }
        try pack.write(to: file)
        return try store.files.store(fileAt: file)
    }

    /// 手机等着原件的一份：登记成附件；送不了的记原因。留最近要过的几份。
    private func sendOriginal(_ path: String, _ stamp: Stamp, in root: URL, _ copy: inout FolderCopy) {
        guard !copy.originals.contains(where: { $0.path == path && $0.stamp == stamp.modified && $0.key != nil }) else { return }
        let file = root.appending(path: path), original: FolderOriginal
        do {
            guard try !Self.isPrivateKey(file) else { throw Failure.privateKey }
            original = FolderOriginal(path: path, stamp: stamp.modified, key: try store.files.store(fileAt: file.realPath))
        } catch { original = FolderOriginal(path: path, stamp: stamp.modified, failure: error.localizedDescription) }
        copy.originals = [original] + copy.originals.filter { $0.path != path }.prefix(19)
    }
}
#endif
