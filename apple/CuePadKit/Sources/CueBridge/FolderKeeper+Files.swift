#if os(macOS)
import CueStore
import CueText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 文件夹里此刻有哪些文件，读成要送的样子。
extension FolderKeeper {
    /// 一个文件夹最多多少份
    private static let countLimit = 100_000
    /// 正文进包的一份最大多少、一个文件夹一共多少；再大的点开才取。
    static let textLimit = 256 << 10
    private static let budget = 48 << 20
    /// 小图只给最近的这么多张；原图不到 `plainPicture` 的直接带原图。
    private static let pictures = 200, plainPicture = 32 << 10

    struct Stamp: Equatable, Sendable {
        let modified: Int
        let size: Int

        init(_ info: stat) { (modified, size) = (info.st_mtimespec.tv_sec * 1_000_000_000 + info.st_mtimespec.tv_nsec, Int(info.st_size)) }
    }

    /// 要送的一份此刻什么样
    struct Found: Equatable, Sendable {
        /// 删掉了的没有
        let stamp: Stamp?
        /// 从分出来起改了哪几处。文件夹自己的没有：读的时候拿上一版比
        var changes: [TextChange]?
        var modified: Int { stamp?.modified ?? 0 }

        func matches(_ file: FolderFile) -> Bool {
            guard let stamp else { return file.kind == .deleted }
            guard file.kind != .deleted, file.stamp == stamp.modified, file.bytes == stamp.size else { return false }
            return changes == nil || changes == file.changes || file.kind != .text
        }
    }

    /// 上一遍看到的：有哪些文件，各自的时刻与大小。
    /// 问 git 有哪些（或走一遍）比逐份看时刻贵好几倍：装着它们的文件夹、`.gitignore` 都没动过（`marks`），名单就没变，照旧用；五秒总归再问一次。
    struct Seen {
        let paths: [String]
        let marks: [String: Stamp]
        let asked: ContinuousClock.Instant
        var stamps: [Stamp?] = []

        func same(as last: Self?) -> Bool { last.map { $0.stamps == stamps && $0.paths == paths } ?? false }
        var found: [String: Found] { Dictionary(zip(paths, stamps).compactMap { path, stamp in stamp.map { (path, Found(stamp: $0)) } }) { $1 } }
    }

    // MARK: 有哪些文件

    /// 此刻有哪些文件、各自的时刻与大小。名单由 git 说：它忽略的（密钥、依赖、构建产物）不送。不是仓库的自己走一遍，点开头的与依赖目录不送。
    /// 是仓库、git 却没说出来的，这一遍就不送：自己走会把它忽略的也带上。
    @concurrent static func see(_ root: URL, _ last: Seen?) async throws -> Seen {
        guard FileManager.default.fileExists(atPath: root.path) else { throw Failure.missing(root.lastPathComponent) }
        let base = root.path + "/"
        var seen: Seen
        if let last, last.asked.duration(to: .now) < .seconds(5), last.marks.allSatisfy({ mark(base + $0.key) == $0.value }) { seen = last } else {
            let paths = isRepository(root) ? try await tracked(root) : try walked(root)
            guard paths.count <= countLimit else { throw Failure.tooBig }
            let watched = Set(paths.map(\.parentPath)).union(paths.filter { $0.lastPart == ".gitignore" })
            seen = Seen(paths: paths, marks: watched.reduce(into: [:]) { $0[$1] = mark(base + $1) }, asked: .now)
        }
        seen.stamps = seen.paths.map { stamp(base + $0, in: root.path) }
        return seen
    }

    private static func mark(_ path: String) -> Stamp? {
        var info = stat()
        return lstat(path, &info) == 0 ? Stamp(info) : nil
    }

    static func isRepository(_ root: URL) -> Bool {
        sequence(first: root) { $0.path == "/" ? nil : $0.deletingLastPathComponent() }.contains { FileManager.default.fileExists(atPath: $0.appending(path: ".git").path) }
    }

    /// 链到文件夹外面的不送。
    private static func stamp(_ path: String, in root: String) -> Stamp? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        if info.st_mode & S_IFMT == S_IFLNK {
            guard URL(filePath: path).realPath.path.hasPrefix(root + "/"), stat(path, &info) == 0 else { return nil }
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Stamp(info)
    }

    private static func tracked(_ root: URL) async throws -> [String] {
        try await git(["ls-files", "-z", "-co", "--exclude-standard"], in: root).split(separator: "\0").map(String.init)
    }

    /// `answers`：退出码是这几个的，也算答了。
    static func git(_ question: [String], in root: URL, answers: ClosedRange<Int32> = 0...0) async throws -> String {
        guard let git = await git.value else { throw Failure.noGit }
        // 只看，不去刷新索引：会和 Agent 正在跑的 git 抢锁
        let environment = ProcessInfo.processInfo.environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { $1 }
        let asked = await ChildProcess.attemptKeepingErrors(git, ["-C", root.path] + question, environment: environment, timeout: .seconds(20))
        switch asked.attempt {
        case .finished(let status, let output) where answers.contains(status): return output
        case .finished: throw Failure.git(asked.errors)
        case .timedOut, .notStarted: throw Failure.git(String(localized: "git 没有响应"))
        }
    }

    /// 没装开发者工具的 Mac 上 `/usr/bin/git` 是个壳，一跑就弹系统的安装窗：先问装没装，跑里面真的那个。
    private static let git = Task<URL?, Never> {
        if let brewed = ["/opt/homebrew/bin/git", "/usr/local/bin/git"].first(where: FileManager.default.isExecutableFile) { return URL(filePath: brewed) }
        guard let tools = await ChildProcess.run(URL(filePath: "/usr/bin/xcode-select"), ["-p"]), tools.status == 0 else { return nil }
        let git = URL(filePath: tools.output.trimmingCharacters(in: .whitespacesAndNewlines)).appending(path: "usr/bin/git")
        return FileManager.default.isExecutableFile(atPath: git.path) ? git : nil
    }

    private static func walked(_ root: URL) throws -> [String] {
        // 整个个人文件夹：太大，走进「文稿」「下载」还会在没人的 Mac 上弹授权窗
        guard !(UserHome.directory.realPath.path + "/").hasPrefix(root.path + "/") else { throw Failure.tooBig }
        let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs])
        var paths: [String] = []
        while let item = walk?.nextObject() as? URL, paths.count <= countLimit {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true { paths.append(item.relativePath) }
            else if ["node_modules", "build", "dist", "DerivedData", "venv", "__pycache__"].contains(item.lastPathComponent) { walk?.skipDescendants() }
        }
        return paths
    }

    // MARK: 读

    /// 先走的一版：名字都有，正文从最近改的起，凑满 `ahead` 为止。没带正文的是不是真的文字，读过的那一版说了算。
    @concurrent static func glance(_ changed: [String: Found], in root: URL) async -> [(file: FolderFile, body: Data)] {
        var left = ahead
        return changed.sorted { $0.value.modified > $1.value.modified }.map { path, found in
            guard let stamp = found.stamp else { return deleted(path, in: root) }
            let picture = isPicture(path)
            if stamp.size <= left, stamp.size <= (picture ? plainPicture : textLimit) {
                left -= stamp.size
                return read(path, stamp, found.changes, in: root, text: true, picture: true, before: FolderView([]))
            }
            return (FolderFile(path: path, kind: picture ? .picture : stamp.size <= textLimit ? .text : .other, bytes: stamp.size, stamp: stamp.modified), Data())
        }
    }

    /// 没变的从上次那份里拿，变了的读文件。
    @concurrent static func read(_ wanted: [String: Found], in root: URL, all: [String: Found], over view: FolderView) async -> [(file: FolderFile, body: Data)] {
        let recent = wanted.keys.sorted { wanted[$0]!.modified > wanted[$1]!.modified }
        var left = budget
        let texts = Set(recent.filter { path in
            guard !isPicture(path), let size = wanted[path]?.stamp?.size, size <= textLimit, size <= left else { return false }
            left -= size
            return true
        })
        let pictured = Set(all.filter { $0.value.stamp != nil && isPicture($0.key) }.sorted { $0.value.modified > $1.value.modified }.prefix(pictures).map(\.key))
        return await withTaskGroup(of: [(file: FolderFile, body: Data)].self) { group in
            let step = 128
            for start in stride(from: 0, to: recent.count, by: step) {
                group.addTask {
                    recent[start..<min(start + step, recent.count)].map { path in
                        let found = wanted[path]!
                        if let old = view.file(path), found.matches(old), !old.isComing, let body = view.body(path) { return (old, body) }
                        guard let stamp = found.stamp else { return deleted(path, in: root) }
                        return read(path, stamp, found.changes, in: root, text: texts.contains(path), picture: pictured.contains(path), before: view)
                    }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    /// 删掉的没有自己的时刻：删它那一下动过装着它的文件夹
    private static func deleted(_ path: String, in root: URL) -> (file: FolderFile, body: Data) {
        var folder = root.appending(path: path).deletingLastPathComponent(), info = stat()
        while lstat(folder.path, &info) != 0, folder.pathComponents.count > 1 { folder.deleteLastPathComponent() }
        return (FolderFile(path: path, kind: .deleted, stamp: Stamp(info).modified), Data())
    }

    private static func read(
        _ path: String, _ stamp: Stamp, _ changes: [TextChange]?, in root: URL, text: Bool, picture: Bool, before view: FolderView
    ) -> (file: FolderFile, body: Data) {
        let url = root.appending(path: path)
        func file(_ kind: FolderFile.Kind) -> FolderFile { FolderFile(path: path, kind: kind, bytes: stamp.size, stamp: stamp.modified) }
        if isPicture(path) {
            guard picture else { return (file(.picture), Data()) }
            if stamp.size <= plainPicture, let plain = try? Data(contentsOf: url) { return (file(.picture), plain) }
            return (file(.picture), CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { Thumb.picture($0, hash: "") }?.image ?? Data())
        }
        guard text, let body = try? Data(contentsOf: url), !body.contains(0), let now = String(data: body, encoding: .utf8) else { return (file(.other), Data()) }
        guard !isPrivateKey(body) else { return (file(.secret), Data()) }
        let last = view.text(path).map { TextMerge.changes($0, now) } ?? []
        return (
            FolderFile(
                path: path, kind: .text, bytes: stamp.size, stamp: stamp.modified, at: last.first?.line ?? view.file(path)?.at,
                changes: changes ?? (last.isEmpty ? nil : last)), body
        )
    }

    /// 私钥只列名字，不论 git 忽不忽略它：绑成项目的可能就是 `~/.ssh`。
    private static func isPrivateKey(_ head: Data) -> Bool {
        let head = String(decoding: head.prefix(80), as: UTF8.self)
        return head.hasPrefix("-----BEGIN ") && head.contains("PRIVATE KEY-----") || head.hasPrefix("PuTTY-User-Key-File")
    }

    static func isPrivateKey(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try isPrivateKey(handle.read(upToCount: 80) ?? Data())
    }

    private static func isPicture(_ path: String) -> Bool {
        UTType(filenameExtension: (path as NSString).pathExtension).map { $0.conforms(to: .image) && !$0.conforms(to: .svg) } ?? false
    }

    // MARK: 手机上改的写回来

    /// 只写得进这个文件夹，和同一个仓库另开的几处。
    static func place(_ path: String, in directory: String) async throws -> URL {
        let root = URL(filePath: directory, directoryHint: .isDirectory).realPath, file = root.appending(path: path).realPath
        let roots = file.path.hasPrefix(root.path + "/") ? [root] : try await checkouts(of: root).map(\.root)
        guard roots.contains(where: { file.path.hasPrefix($0.path + "/") }), !file.pathComponents.contains(".git"), FileManager.default.fileExists(atPath: file.path) else { throw AgentLibraryError.gone }
        return file
    }
}
#endif
