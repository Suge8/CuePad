#if os(macOS)
import CueStore
import Foundation

extension ToolCallDetail {
    @concurrent public static func read(file: URL, calls: [String]) async throws -> ToolCallDetail {
        read(try Data(contentsOf: file, options: .mappedIfSafe), calls: calls)
    }

    /// 按调用 id 在会话的原文里找它的参数与结果。不按各家的行格式解：一行当 JSON 树，认四种形状——
    /// 带这个 id 与参数的对象、指着这个 id 的结果对象（Pi 的 `toolCall`/`toolCallId`、Claude Code 的 `tool_use`/`tool_use_id`、
    /// dsh 的 `tool/call` 的 `callId`、ACP 的 `tool_call` 的 `toolCallId` 与 `rawInput`）；
    /// Codex 做完的一项（同一个对象里带着命令与输出，或各文件的改动；改文件的一步 id 后面接着路径，`CodexHistory.changeCall`）；
    /// OpenCode 的一次工具调用（参数与结果都在它的 `state` 里；会话在它的库里，原文是接口给的各页消息，`OpenCodeRuntime.stepDetail`）。
    /// 读到了却没有这次调用的命令、改动与文字输出（看了一张图、搜了一下网）是一份空的。
    static func read(_ data: Data, calls: [String]) -> ToolCallDetail {
        var commands: [String] = [], diffs: [String] = [], outputs: [String] = []
        var from = data.startIndex
        for call in calls {
            let (id, path) = CodexHistory.changeCall(call)
            let needle = Data("\"\(id)\"".utf8)
            // Claude Code 重写会话文件时同一条结果会留下两行：一次调用只取一份；两次调用各出一样的字是两份
            var called = false, output: String?
            func scan(from start: Data.Index) -> Data.Index? {
                let hits = lines(in: data, from: start, containing: needle)
                for line in hits {
                    guard let tree = try? JSONSerialization.jsonObject(with: line) else { continue }
                    visit(tree) { object in
                        if !called, object["id"] as? String == id
                            || (object["toolCallId"] ?? object["callId"]) as? String == id && (object["rawInput"] ?? object["arguments"]) != nil {
                            if let input = arguments(object["arguments"] ?? object["input"] ?? object["rawInput"]) {
                                called = true
                                if let command = input["command"] as? String { commands.append(command) }
                                diffs += changes(input)
                            } else if let state = object["state"] as? [String: Any], let input = state["input"] as? [String: Any] {
                                called = true
                                if let command = input["command"] as? String { commands.append(command) }
                                diffs += changes(input)
                                output = state["content"].map(text) ?? ""
                            } else if let command = object["command"] as? [String] {
                                called = true
                                commands.append(command.last ?? "")
                                output = object["aggregated_output"] as? String ?? ""
                            } else if let path, let change = (object["changes"] as? [String: [String: Any]])?[path] {
                                called = true
                                diffs.append(change["unified_diff"] as? String ?? diff("", change["content"] as? String ?? "", deleted: change["type"] as? String == "delete"))
                                output = ""
                            }
                        } else if output == nil, (object["toolCallId"] ?? object["tool_use_id"]) as? String == id, let content = object["content"] {
                            output = text(content)
                        }
                    }
                }
                return hits.first?.startIndex
            }
            let first = scan(from: from)
            if !called || output == nil, from > data.startIndex { _ = scan(from: data.startIndex) } else if let first { from = first }
            if let output, !output.isEmpty { outputs.append(output) }
        }
        return ToolCallDetail(
            command: commands.isEmpty ? nil : commands.joined(separator: "\n"), diff: diffs.isEmpty ? nil : diffs.joined(separator: "\n@@\n"),
            output: outputs.joined(separator: "\n")
        ).fitted()
    }

    private static func changes(_ input: [String: Any]) -> [String] {
        func change(_ object: [String: Any]) -> String? {
            guard let old = (object["oldText"] ?? object["old_string"] ?? object["oldString"]) as? String,
                  let new = (object["newText"] ?? object["new_string"] ?? object["newString"]) as? String else { return nil }
            return diff(old, new)
        }
        let edits = ([input] + (input["edits"] as? [[String: Any]] ?? [])).compactMap(change)
        if edits.isEmpty, input["path"] ?? input["file_path"] != nil, let written = input["content"] as? String { return [diff("", written)] }
        return edits
    }

    private static func diff(_ old: String, _ new: String, deleted: Bool = false) -> String {
        func rows(_ text: String, _ sign: String) -> [String] {
            text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).map { sign + $0 }
        }
        return (deleted ? rows(new, "-") : rows(old, "-") + rows(new, "+")).joined(separator: "\n")
    }

    /// dsh 的参数是一段 JSON 字符串；ACP（Grok、Antigravity）的在 `rawInput` 里
    private static func arguments(_ value: Any?) -> [String: Any]? {
        if let input = value as? [String: Any] { return input }
        guard let text = value as? String else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// ACP 的结果块多包一层：`{"type": "content", "content": {"type": "text", …}}`
    private static func text(_ content: Any) -> String {
        if let text = content as? String { return text }
        return (content as? [[String: Any]] ?? []).compactMap { ($0["text"] ?? ($0["content"] as? [String: Any])?["text"]) as? String }.joined(separator: "\n")
    }

    private static func visit(_ node: Any, _ found: ([String: Any]) -> Void) {
        if let object = node as? [String: Any] {
            found(object)
            for child in object.values { visit(child, found) }
        } else if let list = node as? [Any] {
            for child in list { visit(child, found) }
        }
    }

    private static func lines(in data: Data, from start: Data.Index, containing needle: Data) -> [Data] {
        var found: [Data] = [], from = start
        while let hit = data.range(of: needle, in: from..<data.endIndex) {
            let start = data[..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let end = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
            found.append(data[start..<end])
            from = end
        }
        return found
    }
}
#endif
