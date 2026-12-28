#if os(macOS)
import CueStore
import CueText
import Foundation

typealias Tools = ChatMessage.Tools

/// 调用在助手消息里，成败在后面的工具结果行里，所以调用先挂起，结果到了再落进 `ChatMessage.Tools`（只记是什么、用了多久，不记工具输出）。一轮结束时没等到结果的（被中止）按成功算。
struct ToolLog: Codable, Equatable {
    private var activity = Tools()
    private var running: [Tools.Item] = []

    mutating func start(id: String, name: String, arguments: ToolArguments, cwd: String?, at start: Date) {
        var step = Tools.Item(tool: name, arguments, cwd: cwd)
        guard step.kind != .command || step.target.prefixMatch(of: Self.preview) == nil else { return }
        step.calls = [id]
        step.at = start
        running.removeAll { $0.calls == [id] }
        running.append(step)
    }

    private static var preview: Regex<Substring> { /(?:'[^']*\/|[^\s']*\/)?cuepad'?\s+show(?:\s|$)/ }

    /// 用时照 Agent 自己记的（`took`）；没记的从发起到结果写下（`end`）
    mutating func finish(id: String, failed: Bool, images: [String] = [], at end: Date, took: TimeInterval? = nil) {
        guard let index = running.firstIndex(where: { $0.calls == [id] }) else { return }
        var step = running.remove(at: index)
        step.failed = failed
        step.images = images.isEmpty ? nil : images
        step.took = took ?? step.at.map(end.timeIntervalSince)
        settle(step)
    }

    /// 还没有结果的不再等：会话崩了、被中止的，结果不会来了，不能一直算在跑。照做过的列着，真来了结果也照样记，只是没有用时
    mutating func stopWaiting() {
        for index in running.indices { running[index].at = nil }
    }

    mutating func requested(context: Int, recached: Int, warmUntil: Date, estimated: Bool) {
        let missed = (activity.cache?.recached ?? 0) + recached
        activity.cache = Tools.Cache(recached: missed > 0 ? missed : nil, context: context, warmUntil: warmUntil, estimated: estimated ? true : nil)
    }

    mutating func say(_ text: String, at: Date, record: UUID?) {
        var said = Tools.Item(kind: .said, target: text)
        said.at = at
        said.record = record
        activity.record(said)
    }

    /// 还没有结果的排在最后，都列出来
    var soFar: Tools? {
        var tools = activity
        tools.steps += running.count
        tools.items += running
        return tools == Tools() ? nil : tools
    }

    func summary() -> Tools? {
        var log = self
        log.stopWaiting()
        for step in log.running { log.settle(step) }
        if let answer = log.activity.items.lastIndex(where: { $0.kind == .said }) { log.activity.items.remove(at: answer) }
        return log.activity == Tools() ? nil : log.activity
    }

    private mutating func settle(_ step: Tools.Item) {
        let segment = activity.items.lastIndex { $0.kind == .said }.map { $0 + 1 } ?? 0
        guard !step.failed, step.kind == .edit || step.kind == .read,
              let index = activity.items[segment...].firstIndex(where: { $0.kind == step.kind && $0.target == step.target && !$0.failed })
        else { return activity.record(step) }
        var item = activity.items[index]
        item.added = item.added.map { $0 + (step.added ?? 0) } ?? step.added
        item.removed = item.removed.map { $0 + (step.removed ?? 0) } ?? step.removed
        let fresh = (step.images ?? []).filter { !(item.images ?? []).contains($0) }
        if !fresh.isEmpty { item.images = (item.images ?? []) + fresh }
        item.calls = (item.calls ?? []) + (step.calls ?? [])
        item.took = item.took.map { $0 + (step.took ?? 0) } ?? step.took
        activity.items[index] = item
    }
}

/// 一次模型请求的用量里与缓存有关的几项，各家的键名都认（Pi：`input`、`cacheRead`、`cacheWrite`、`cacheWrite1h`；
/// Claude Code 照 Anthropic 的 `usage`）。哪一项类型不对就当没有：不能因为用量丢掉整行消息。
struct CacheUsage: Decodable {
    var read = 0
    var fresh = 0
    /// Agent 报了写进哪一档才知道（Anthropic 的 5 分钟与 1 小时）；只读没写的那次不报，沿用上一次的。
    var lifetime: TimeInterval?

    private enum Keys: String, CodingKey {
        case input, cacheRead, cacheWrite, cacheWrite1h
        case inputTokens = "input_tokens", readTokens = "cache_read_input_tokens", writeTokens = "cache_creation_input_tokens"
        case creation = "cache_creation"
    }
    private enum Tiers: String, CodingKey { case hour = "ephemeral_1h_input_tokens", minutes = "ephemeral_5m_input_tokens" }

    init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: Keys.self) else { return }
        func int(_ key: Keys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
        read = int(.cacheRead) + int(.readTokens)
        fresh = int(.input) + int(.cacheWrite) + int(.inputTokens) + int(.writeTokens)
        let tiers = try? c.nestedContainer(keyedBy: Tiers.self, forKey: .creation)
        func tier(_ key: Tiers) -> Int { (try? tiers?.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
        if int(.cacheWrite1h) > 0 || tier(.hour) > 0 { lifetime = 3_600 } else if tier(.minutes) > 0 { lifetime = 300 }
    }
}

struct ToolArguments: Decodable {
    var path: String?
    var command: String?
    var pattern: String?
    var content: String?
    private var changes: [(old: String, new: String)] = []

    private enum Keys: String, CodingKey {
        case path, file_path, command, pattern, query, content, edits, oldText, newText, old_string, new_string
    }

    init() {}

    init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: Keys.self) else { return }
        func string(_ key: Keys) -> String? { try? c.decodeIfPresent(String.self, forKey: key) }
        struct Edit: Decodable { var oldText: String?; var newText: String? }
        path = string(.path) ?? string(.file_path)
        command = string(.command)
        pattern = string(.pattern) ?? string(.query)
        content = string(.content)
        for edit in (try? c.decodeIfPresent([Edit].self, forKey: .edits)) ?? [] { changes.append((edit.oldText ?? "", edit.newText ?? "")) }
        if let old = string(.oldText) ?? string(.old_string), let new = string(.newText) ?? string(.new_string) { changes.append((old, new)) }
    }

    var lineChange: (added: Int, removed: Int)? {
        guard !changes.isEmpty else { return nil }
        return changes.reduce((0, 0)) { total, change in
            let old = Self.lines(change.old), new = Self.lines(change.new)
            let difference = new.difference(from: old)
            return (total.0 + difference.insertions.count, total.1 + difference.removals.count)
        }
    }

    static func lines(_ text: String) -> [Substring] {
        text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).dropLast(text.hasSuffix("\n") ? 1 : 0).map { $0 }
    }
}

private extension Tools.Item {
    init(tool name: String, _ arguments: ToolArguments, cwd: String?) {
        let file = arguments.path.map { Self.relative($0, to: cwd) }
        let line = arguments.command.flatMap(Self.told), toCue = arguments.command.flatMap(Self.toCue)
        let kind = toCue == nil ? Tools.Kind(tool: name) : .talk
        let target: String = switch kind {
        case .edit, .read: file ?? name
        case .command: line ?? name
        case .talk: toCue ?? name
        case .search: arguments.pattern ?? file ?? name
        default: name
        }
        let change = kind == .edit ? arguments.lineChange : nil
        let written = kind == .edit ? arguments.content.map { ToolArguments.lines($0).count } : nil
        self.init(kind: kind, target: target.clipped(Tools.targetLimit), added: change?.added ?? written, removed: change?.removed)
    }

    private static func told(_ command: String) -> String? {
        guard let line = command.split(whereSeparator: \.isNewline).lazy.map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        let run = line.replacing(/^(?:(?:cd\s+(?:"[^"]*"|'[^']*'|[^\s;&\\"'`()]+)\s*(?:&&|;)|[A-Za-z_]\w*=(?:"[^"]*"|'[^']*'|[^\s;&\\"'`()]*)(?:\s*(?:&&|;)|\s))\s*)+/, with: "")
        return run.isEmpty || run.hasPrefix("#") ? line : run
    }

    /// `cuepad cue ask '…'`：它对 Cue 说的话，不算一条命令；写那句话的头一行，后面接着的命令不带上
    private static func toCue(_ command: String) -> String? {
        let verb = /(?:^|[;&\n])\s*(?:'[^'\n]*\/|[^\s']*\/)?cuepad'?\s+cue\s+(?:ask|tell)\s+(?:("\$\(cat\s+<<)[^\n]*\n)?/
        guard let found = command.firstMatch(of: verb) else { return nil }
        let line = command[found.range.upperBound...].prefix { !$0.isNewline }
        if found.1 != nil { return String(line) }
        guard let said = line.prefixMatch(of: /'((?:[^']|'\\'')+)|"((?:[^"\\]|\\.)+)|([^-'"&;|][^&;|]*)/)?.output else { return nil }
        return (said.1 ?? said.2 ?? said.3)?.replacing("'\\''", with: "'").trimmingCharacters(in: .whitespaces)
    }

    private static func relative(_ path: String, to cwd: String?) -> String {
        if let cwd, path.hasPrefix(cwd + "/") { return String(path.dropFirst(cwd.count + 1)) }
        let home = UserHome.directory.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
#endif
