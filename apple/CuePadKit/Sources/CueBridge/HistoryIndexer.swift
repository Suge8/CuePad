#if os(macOS)
import CueStore
import Foundation
import OSLog
import Synchronization

/// 一家会话文件的唯一读者：开着 App 时只有一个，断开、重连也是它。
public final class HistoryIndexer: Sendable {
    private let agent: AgentKind
    private let format: SessionFileFormat
    private let root: URL
    private let transcriptWindow: TimeInterval
    private let files: AttachmentFiles
    private let start: @Sendable (URL) async -> HistoryStart?
    private let asked = Mutex(Asked())

    private struct Asked {
        var sessions: [URL: String] = [:]
        var queue: AsyncStream<Step>.Continuation?
    }

    private static let log = Logger(subsystem: AppIdentity.id, category: "history")
    private static let liveCacheLimit = 64

    public init?(
        agent: AgentKind, paths: AgentPaths, transcriptWindow: TimeInterval = .infinity, files: AttachmentFiles,
        start: @escaping @Sendable (URL) async -> HistoryStart?
    ) {
        guard let format = agent.facts.sessionFiles else { return nil }
        self.agent = agent
        self.format = format
        root = format.directory(paths)
        self.transcriptWindow = transcriptWindow
        self.files = files
        self.start = start
    }

    /// 从头读出这个会话的整段对话：他点开了、库里没有的，和新读出的几句接不上库里那段的。
    /// 与别的读取排同一条队：另开一份读，先读的可能后写，把读到哪与摘要倒回去。没在读时先记着，起来接着读
    public func restore(_ session: String, in file: URL) {
        asked.withLock { asked in
            if asked.sessions.updateValue(session, forKey: file) == nil { asked.queue?.yield(.restore(file)) }
        }
    }

    public func events(
        following liveFiles: some AsyncSequence<Set<URL>, Never> & Sendable, scope: HistoryScope
    ) -> AsyncStream<HistoryEvent> {
        let (steps, queue) = AsyncStream<Step>.makeStream()
        asked.withLock { asked in
            asked.queue = queue
            for file in asked.sessions.keys { queue.yield(.restore(file)) }
        }
        return AsyncStream { continuation in
            let task = Task(priority: .utility) { await run(steps, queue, continuation, following: liveFiles, scope: scope) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @concurrent private func run(
        _ steps: AsyncStream<Step>, _ queue: AsyncStream<Step>.Continuation, _ continuation: AsyncStream<HistoryEvent>.Continuation,
        following liveFiles: some AsyncSequence<Set<URL>, Never> & Sendable, scope: HistoryScope
    ) async {
        let root = self.root.realPath
        let follower = FileFollower()
        defer { follower.stop() }
        let sidecars = Mutex<[String: [URL]]>([:])
        let following = Task { [format] in
            var last: Set<URL>?
            for await files in liveFiles where files != last {
                last = files
                let mine = files.map(\.realPath).filter { Self.isSessionFile($0.path, under: root, format: format) }
                let named = format.sidecar.map { sidecar in Dictionary(grouping: mine) { sidecar.file($0).realPath.path } } ?? [:]
                sidecars.withLock { $0 = named }
                follower.follow(only: Set(mine.map(\.path)).union(named.keys))
            }
        }
        defer { following.cancel() }
        var live = LiveCache(limit: Self.liveCacheLimit)
        var excluded: Set<URL> = []

        func index(_ file: URL, size: UInt64? = nil, remember: Bool, restoring session: String? = nil) async {
            let base: HistoryStart?
            if let cached = live[file] { base = cached } else { base = await start(file) }
            // 排上之后断开了这家，库里已经没有它：不写回来
            if session != nil, base == nil { return }
            let written = Self.modified(file)
            let recent = written.map { $0 > Date.now.addingTimeInterval(-transcriptWindow) } ?? true
            let wanted = session != nil || recent || base?.hasTranscript == true
            let from = session != nil || wanted && base?.hasTranscript != true ? nil : base?.checkpoint
            let checkpoint: HistoryCheckpoint
            var update: HistoryUpdate?
            let sidecarWritten = format.sidecar.flatMap { Self.modified($0.file(file)) }
            if let from, let size, let written, from.isCurrent(size: size, modified: written, sidecarModified: sidecarWritten) {
                checkpoint = from
            } else {
                var read: HistoryUpdate
                do { read = try History.index(file: file, agent: agent, from: from, transcript: wanted, modified: written, files: files) } catch {
                    if session != nil { Self.log.error("没读回 \(file.lastPathComponent, privacy: .public) 的整段对话：\(String(describing: error), privacy: .public)") }
                    return
                }
                // 这条路径后来给了别的会话：要补的那个已经不在这里
                if let session, read.sessionID != session { return }
                checkpoint = read.checkpoint
                if let known = base?.checkpoint { read.renamed = checkpoint.name != known.name }
                update = read
            }
            if remember { live[file] = HistoryStart(checkpoint: checkpoint, hasTranscript: wanted || base?.hasTranscript == true) }
            if checkpoint.excluded {
                excluded.insert(file)
                return
            }
            guard format.isSession(checkpoint) else { return }
            guard let update, update.bytesRead > 0 || update.renamed
                || base?.checkpoint.map({ $0.modified != checkpoint.modified || $0.sidecarModified != checkpoint.sidecarModified }) ?? true
            else { return }
            continuation.yield(.updated(update))
        }

        let found = Self.sessionFiles(under: root, format: format).filter { scope.covers(sessionID: format.sessionID(of: $0.url)) }
        let forwarding = Task { for await path in follower.paths { queue.yield(.changed(path)) } }
        defer { forwarding.cancel() }
        queue.yield(.backfill(rank: 0))
        var followed: Set<URL> = []
        for await step in steps {
            if Task.isCancelled { return }
            switch step {
            case .changed(let path):
                for file in sidecars.withLock({ $0[path] }) ?? [URL(filePath: path)] {
                    await index(file, remember: true)
                    followed.insert(file)
                }
            case .restore(let file):
                guard let session = asked.withLock({ $0.sessions.removeValue(forKey: file) }) else { continue }
                await index(file, remember: true, restoring: session)
            case .backfill(let rank) where rank < found.count:
                let file = found[rank]
                if !followed.contains(file.url) { await index(file.url, size: file.size, remember: rank < Self.liveCacheLimit) }
                queue.yield(.backfill(rank: rank + 1))
            case .backfill:
                let sessionFiles = followed.union(found.map(\.url)).subtracting(excluded)
                continuation.yield(.backfillFinished(sessionFiles: scope == .all ? Array(sessionFiles) : nil))
            }
        }
    }

    /// 回填一个文件排一步，读完才排下一个：读的规则换了时从头重读一遍要好几分钟，在跑的会话这期间写的插在中间读
    private enum Step {
        case backfill(rank: Int)
        case changed(String)
        case restore(URL)
    }

    private static func isSessionFile(_ path: String, under root: URL, format: SessionFileFormat) -> Bool {
        let url = URL(filePath: path)
        guard format.matches(url) else { return false }
        var parent = url
        for _ in 0..<format.depth { parent = parent.deletingLastPathComponent() }
        return parent.path == root.path
    }

    /// 此刻的：列目录时取到的值留在 `URL` 里，隔几分钟才读到这个文件时已经旧了
    static func modified(_ file: URL) -> Date? {
        var file = file
        file.removeAllCachedResourceValues()
        return try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func sessionFiles(under root: URL, format: SessionFileFormat) -> [(url: URL, modified: Date, size: UInt64?)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var files: [(url: URL, modified: Date, size: UInt64?)] = []
        for case let url as URL in walker {
            guard walker.level == format.depth else { continue }
            walker.skipDescendants()
            guard format.matches(url) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            files.append((url, values?.contentModificationDate ?? .distantPast, values?.fileSize.map(UInt64.init)))
        }
        return files.sorted { $0.modified > $1.modified }
    }

    private struct LiveCache {
        let limit: Int
        private var values: [URL: HistoryStart] = [:]
        private var order: [URL] = []

        subscript(file: URL) -> HistoryStart? {
            get { values[file] }
            set {
                order.removeAll { $0 == file }
                guard let newValue else { values[file] = nil; return }
                values[file] = newValue
                order.append(file)
                if order.count > limit { values[order.removeFirst()] = nil }
            }
        }
    }
}
#endif
