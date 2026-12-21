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

/// 两个打开的描述符是不是同一个文件（同一设备上的同一 inode）
func isSameFile(_ a: Int32, _ b: Int32) -> Bool {
    var first = stat(), second = stat()
    return fstat(a, &first) == 0 && fstat(b, &second) == 0 && first.st_dev == second.st_dev && first.st_ino == second.st_ino
}

/// `open` 失败的这个错误说的是路径上没有它（或上面某一层不是目录），而不是这个进程一时打不开（描述符用尽之类）
func isMissing(_ code: Int32) -> Bool { code == ENOENT || code == ENOTDIR }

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
            arm(path)
            continuation.yield(path)
        }

        private func arm(_ path: String) {
            files.removeValue(forKey: path)?.cancel()
            guard !stopped else { return }
            let (target, descriptor) = Self.watchable(path)
            guard descriptor >= 0 else { return }
            let isFile = target == path
            // 目录自己被删、被改名也要知道：删一棵目录时先删里面的文件（这里收到一次 write、重新盯上还在的这一层），
            // 随后这一层也没了，只盯 write 就再也等不到
            let mask: DispatchSource.FileSystemEvent = isFile ? [.write, .extend, .delete, .rename] : [.write, .delete, .rename]
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: mask, queue: queue)
            source.setEventHandler { [self, unowned source] in
                if isFile && source.data.isDisjoint(with: [.delete, .rename]) { continuation.yield(path) } else { descend(path) }
            }
            // kqueue 的注册在 resume 之后由别的线程异步完成，何时完成不保证；注册生效前打开的这一层被删、换掉，底下建出了更深的一层，
            // 或文件被追加，都没有事件：会一直盯着一个已经不在的目录，追加的那段读不到。能保证的只是注册回调在注册之后才跑：在那里再看一遍，
            // 不是此刻最深的那个文件就重盯，盯的是文件就报一次
            source.setRegistrationHandler { [self] in
                let now = Self.watchable(path)
                defer { close(now.descriptor) }
                if now.descriptor >= 0 && !isSameFile(now.descriptor, descriptor) { descend(path) } else if isFile { continuation.yield(path) }
            }
            source.setCancelHandler { close(descriptor) }
            files[path] = source
            source.resume()
        }

        /// 这条路径上此刻打得开的最深一层：它自己，或最近的上层。打不开不等于不存在：没有读权限的文件 `O_EVTONLY` 也打不开，
        /// 按"在不在"分两路会在这种文件上互相等对方（盯目录的看它在、去盯文件，盯文件的打不开、回去盯目录）。
        /// 打不开的原因不在路径上（描述符用尽之类）时不往上找，描述符为 -1：说明不了这条路径变了。
        private static func watchable(_ path: String) -> (path: String, descriptor: Int32) {
            var target = path
            while true {
                let descriptor = open(target, O_EVTONLY)
                if descriptor >= 0 || target == "/" { return (target, descriptor) }
                let code = errno
                guard isMissing(code) || code == EACCES || code == EPERM else { return (target, -1) }
                target = (target as NSString).deletingLastPathComponent
            }
        }
    }
}
#endif
