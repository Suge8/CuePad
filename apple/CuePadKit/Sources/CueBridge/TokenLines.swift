#if os(macOS)
import CueStore
import Foundation

/// 各家的会话文件里，哪几行记着请求模型用掉的 token、怎么读。每次请求只算一次：从别的会话抄来的、重复写的都不算。
struct TokenLines: Sendable {
    /// 接着往下读要记得的
    struct Cursor: Codable, Sendable {
        /// 这个会话建立的时刻（文件头写着的，没写的看文件哪一刻建的）：比它早的是从别的会话抄来的
        var born: Date?
        /// 上一次算过的那次请求
        var counted: String?
        /// 正读着的这一轮是抄来的（Codex）
        var copied = false
    }

    struct Spent {
        let at: Date
        let count: TokenCount
        /// Anthropic 给这次请求的编号（`msg_…`）
        var id: Substring?
    }

    /// 带着这几样之一的行才解：别的行（工具输出占会话文件的绝大部分）扫一遍就过去
    let marks: [Data]
    let read: @Sendable (JSONValue, inout Cursor) -> Spent?

    private init(_ marks: String..., read: @escaping @Sendable (JSONValue, inout Cursor) -> Spent?) {
        self.marks = marks.map { Data($0.utf8) }
        self.read = read
    }

    func spent(_ line: UnsafeRawBufferPointer, _ cursor: inout Cursor) -> Spent? {
        guard let base = line.baseAddress, marks.contains(where: { mark in mark.withUnsafeBytes { memmem(base, line.count, $0.baseAddress, $0.count) != nil } }),
              let data = line.borrowedData, let value = JSONValue.parse(data), let spent = read(value, &cursor), spent.count.total > 0 else { return nil }
        return spent
    }

    /// 分叉出来的会话把旧的那段原样抄进自己的文件，时刻也是旧的。压缩对话的那次请求单独一行。
    static let pi = TokenLines(#""type":"session""#, #""role":"assistant""#, #""type":"compaction""#) { line, cursor in
        guard let at = date(line["timestamp"]) else { return nil }
        if line["type"]?.string == "session" { cursor.born = cursor.born ?? at }
        guard at >= cursor.born ?? at, let usage = line["message"]?["usage"] ?? line["usage"] else { return nil }
        return Spent(at: at, count: TokenCount(fresh: int(usage, "input") + int(usage, "cacheWrite"), cached: int(usage, "cacheRead"), output: int(usage, "output")),
            id: line["message"]?["responseId"]?.string.flatMap { id in id.range(of: "msg_").map { id[$0.lowerBound...] } })
    }

    /// 一次请求按内容块拆成几行写，每行带同一份用量。分叉出来的把旧的那段原样抄进自己的文件，文件头不写建立的时刻。
    static let claude = TokenLines(#""type":"assistant""#) { line, cursor in
        guard line["type"]?.string == "assistant", let at = date(line["timestamp"]), let message = line["message"], let usage = message["usage"],
              at >= cursor.born ?? at, let id = message["id"]?.string, id != cursor.counted else { return nil }
        cursor.counted = id
        return Spent(at: at, count: TokenCount(
            fresh: int(usage, "input_tokens") + int(usage, "cache_creation_input_tokens"), cached: int(usage, "cache_read_input_tokens"), output: int(usage, "output_tokens")),
            id: id[...])
    }

    /// 同一次请求可能写两行，累计数不变的是重复的。0.172 之前分叉出来的会话把旧的那段抄进来、时刻却是抄的那一刻，靠每一轮编号（UUIDv7）里的时刻认。
    static let codex = TokenLines(#""session_meta""#, #""turn_context""#, #""task_started""#, #""token_count""#) { line, cursor in
        guard let payload = line["payload"] else { return nil }
        if line["type"]?.string == "session_meta" { cursor.born = cursor.born ?? date(payload["timestamp"]) ?? date(line["timestamp"]) }
        if let turn = payload["turn_id"]?.string.flatMap(UUID.init(uuidString:)).flatMap(born) { cursor.copied = turn < cursor.born ?? turn }
        guard payload["type"]?.string == "token_count", let info = payload["info"], let usage = info["last_token_usage"], let at = date(line["timestamp"]),
              let total = info["total_token_usage"]?["total_tokens"]?.int.map(String.init), total != cursor.counted else { return nil }
        cursor.counted = total
        guard !cursor.copied else { return nil }
        let cached = int(usage, "cached_input_tokens")
        return Spent(at: at, count: TokenCount(fresh: int(usage, "input_tokens") - cached, cached: cached, output: int(usage, "output_tokens")))
    }

    /// 一轮做完写一份这一轮的合计，输入里含缓存命中的。
    static let grok = TokenLines(#""turn_completed""#) { line, _ in
        guard let params = line["params"], let usage = params["update"]?["usage"],
              let at = params["_meta"]?["agentTimestampMs"]?.number.map({ $0 / 1000 }) ?? line["timestamp"]?.number else { return nil }
        let cached = int(usage, "cachedReadTokens")
        return Spent(at: Date(timeIntervalSince1970: at), count: TokenCount(fresh: int(usage, "inputTokens") - cached, cached: cached, output: int(usage, "outputTokens")))
    }

    static let dsh = TokenLines(#""type":"session""#, #""type":"assistant/message""#) { line, cursor in
        if line["type"]?.string == "session" { cursor.born = cursor.born ?? line["createdAt"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) } }
        guard let at = line["time"]?.number.map({ Date(timeIntervalSince1970: $0 / 1000) }), at >= cursor.born ?? at, let usage = line["data"]?["usage"] else { return nil }
        return Spent(at: at, count: TokenCount(
            fresh: int(usage, "inputTokens") + int(usage, "cacheWriteTokens"), cached: int(usage, "cacheReadTokens"), output: int(usage, "outputTokens")))
    }

    private static func int(_ usage: JSONValue, _ key: String) -> Int { usage[key]?.int ?? 0 }

    private static func date(_ value: JSONValue?) -> Date? { value?.string.flatMap { try? Date($0, strategy: timestampStyle) } }

    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// UUIDv7 里的时刻
    private static func born(_ id: UUID) -> Date? {
        let bytes = id.uuid
        guard bytes.6 >> 4 == 7 else { return nil }
        let stamp = [bytes.0, bytes.1, bytes.2, bytes.3, bytes.4, bytes.5].reduce(0) { $0 << 8 | Int64($1) }
        return Date(timeIntervalSince1970: Double(stamp) / 1000)
    }
}

/// 把会话文件里新写的用量记进账（`CueStore.recordTokens`）。会话列表不列的子代理也有自己的文件，照样算：会话目录底下不论第几层都读。
/// 同一次请求两家都可能记：Pi 的模型网关用 Claude Code 去请求，Claude Code 也留一份会话文件。按请求编号认，先读到的那份算。
public actor TokenReader {
    private let paths: AgentPaths
    private let store: CueStore
    private let host: String
    /// 读过的请求编号在哪个文件里。两家前后脚写，只留一天的
    private var seen: [Substring: (path: String, at: Date)] = [:]

    private static let most = 200, remembered: TimeInterval = 86_400

    public init(paths: AgentPaths, store: CueStore, host: String) { (self.paths, self.store, self.host) = (paths, store, host) }

    public func catchUp(_ agents: Set<AgentKind>) async throws {
        defer {
            let recent = Date.now - Self.remembered
            seen = seen.filter { $0.value.at > recent }
        }
        for agent in agents {
            guard let format = agent.facts.sessionFiles else { continue }
            let known = try await store.tokenFiles(of: agent)
            var batch: [TokenFile] = []
            for (file, size, born) in Self.files(under: format.directory(paths).realPath, format) {
                try Task.checkCancellation()
                let last = known[file.path]
                guard size != last?.offset, let new = try? read(file, size: size, born: born, from: last, agent, format.tokens) else { continue }
                batch.append(new)
                if batch.count == Self.most {
                    try await store.recordTokens(batch, host: host)
                    batch = []
                }
            }
            if !batch.isEmpty { try await store.recordTokens(batch, host: host) }
        }
    }

    private static func files(under root: URL, _ format: SessionFileFormat) -> [(url: URL, size: UInt64, born: Date?)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .creationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        var files: [(URL, UInt64, Date?)] = []
        for case let url as URL in walker where format.matches(url) {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, let size = values.fileSize else { continue }
            files.append((url, UInt64(size), values.creationDate))
        }
        return files
    }

    /// 文件只往后添：变短了、上次读到的地方不是行尾的，是整个换过，从头读。
    private func read(_ file: URL, size: UInt64, born: Date?, from last: (offset: UInt64, cursor: Data)?, _ agent: AgentKind, _ lines: TokenLines) throws -> TokenFile {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var start: UInt64 = 0, cursor = TokenLines.Cursor()
        if let last, last.offset > 0, last.offset <= size, try History.endsLine(handle, at: last.offset), let known = try? JSONDecoder().decode(TokenLines.Cursor.self, from: last.cursor) {
            (start, cursor) = (last.offset, known)
        } else if agent == .claudeCode {
            cursor.born = born
        }
        var days: [TokenDay: TokenCount] = [:]
        let offset = try History.forEachLine(handle, from: start, size: size) { line in
            autoreleasepool {
                guard let spent = lines.spent(line, &cursor) else { return }
                if let id = spent.id {
                    guard seen[id].map({ $0.path == file.path }) ?? true else { return }
                    seen[id] = (file.path, spent.at)
                }
                days[TokenDay(spent.at), default: TokenCount()] += spent.count
            }
        }
        return TokenFile(path: file.path, agent: agent, offset: offset, cursor: try JSONEncoder().encode(cursor), days: days, whole: start == 0)
    }
}
#endif
