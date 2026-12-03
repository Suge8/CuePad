#if os(macOS)
import Foundation

extension URL {
    /// 解析符号链接后的真实路径（`realpath`：`/tmp` 是 `/private/tmp`），目录里列出来的、Codex 信任钩子认的都是它；
    /// 路径还不存在时解析最近的已存在上层，再接上其余部分。不用 `resolvingSymlinksInPath`：它会把 `/private` 又去掉。
    var realPath: URL {
        guard let resolved = Darwin.realpath(path, nil) else {
            let parent = deletingLastPathComponent()
            return parent.path == path ? self : parent.realPath.appending(path: lastPathComponent)
        }
        defer { free(resolved) }
        return URL(filePath: String(cString: resolved))
    }
}

/// 还没建出来的（Pi 第一条回答落盘前不建会话文件，连所在目录也可能还没有）盯最近的已存在上层目录，一级级往下，建出来时切过去并报一次；被删或换掉后盯同一路径上的新文件。
/// 不用 FSEvents：fseventsd 转发的事件实测中位晚 3 秒、负载高时晚到 5 分多钟，几次写并成一次，开着写的文件只在关闭时报。
/// 一个文件一个文件描述符（App 启动时放宽了上限）。
final class FileFollower: Sendable {
    let paths: AsyncStream<String>
    private let core: Core

    init() {
        let (paths, continuation) = AsyncStream<String>.makeStream()
        self.paths = paths
        core = Core(continuation: continuation)
    }

    func follow(only paths: Set<String>) {
        core.queue.sync { core.follow(only: paths) }
    }

    func stop() {
        core.queue.sync { core.stop() }
    }

    deinit { stop() }

    private final class Core: @unchecked Sendable {
        let continuation: AsyncStream<String>.Continuation
        let queue = DispatchQueue(label: "cuepi.follow")
        private var files: [String: DispatchSourceFileSystemObject] = [:]
        private var stopped = false

        init(continuation: AsyncStream<String>.Continuation) {
            self.continuation = continuation
        }

        func follow(only paths: Set<String>) {
            guard !stopped else { return }
            for path in Set(files.keys).subtracting(paths) {
                files.removeValue(forKey: path)?.cancel()
                continuation.yield(path)
            }
            for path in paths where files[path] == nil { descend(path) }
        }

        func stop() {
            stopped = true
            for source in files.values { source.cancel() }
            files = [:]
            continuation.finish()
        }

        private func descend(_ path: String) {
            _ = arm(path)
            continuation.yield(path)
        }

        private func arm(_ path: String) -> Bool {
            files.removeValue(forKey: path)?.cancel()
            guard !stopped else { return false }
            let (target, descriptor) = Self.watchable(path)
            guard descriptor >= 0 else { return false }
            guard target != path else {
                files[path] = source(descriptor, [.write, .extend, .delete, .rename]) { [self] events in
                    if !events.isDisjoint(with: [.delete, .rename]) { _ = arm(path) }
                    continuation.yield(path)
                }
                return true
            }
            // 目录自己被删、被改名也要知道：删一棵目录时先删里面的文件（这里收到一次 write、重新盯上还在的这一层），
            // 随后这一层也没了，只盯 write 就再也等不到
            files[path] = source(descriptor, [.write, .delete, .rename]) { [self] _ in descend(path) }
            // 盯上之前那一下里往下建出来的没有事件：再看一遍，能盯得更深就切过去
            let now = Self.watchable(path)
            close(now.descriptor)
            if now.path != target { descend(path) }
            return false
        }

        private func source(
            _ descriptor: Int32, _ mask: DispatchSource.FileSystemEvent, _ handle: @escaping (DispatchSource.FileSystemEvent) -> Void
        ) -> DispatchSourceFileSystemObject {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: mask, queue: queue)
            source.setEventHandler { [unowned source] in handle(source.data) }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return source
        }

        /// 这条路径上此刻打得开的最深一层：它自己，或最近的上层。打不开不等于不存在：没有读权限的文件 `O_EVTONLY` 也打不开，
        /// 按"在不在"分两路会在这种文件上互相等对方（盯目录的看它在、去盯文件，盯文件的打不开、回去盯目录）。
        private static func watchable(_ path: String) -> (path: String, descriptor: Int32) {
            var target = path
            while true {
                let descriptor = open(target, O_EVTONLY)
                if descriptor >= 0 || target == "/" { return (target, descriptor) }
                target = (target as NSString).deletingLastPathComponent
            }
        }
    }
}
#endif
