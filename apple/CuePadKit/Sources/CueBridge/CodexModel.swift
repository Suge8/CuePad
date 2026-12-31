#if os(macOS)
import CueStore
import CueText
import Foundation

/// `model/list` 里的一个模型：强度是 Codex 的 `ReasoningEffort`（`none` 即关闭；`ultra` 等 CuePad 没有的档丢掉）；
/// fast 只取 `serviceTiers` 里的 `priority`。
struct CodexModel {
    let id: String
    let name: String
    let efforts: [ThinkingLevel]
    let seesImages: Bool
    let supportsFast: Bool
    let isDefault: Bool

    /// 模型的提供方写成 Codex 自己（`AgentKind.modelProvider`），不用线程上的 `modelProvider`（openai 等）：Codex 的模型 id 在它自己的命名空间里。
    static let provider = AgentKind.codex.modelProvider!

    var option: ModelOption { option(on: AgentKind.codex.quotaAccount) }

    func option(on account: ModelAccount?) -> ModelOption {
        ModelOption(key: ModelKey(provider: Self.provider, id: id), name: name, thinkingLevels: efforts, acceptsImages: seesImages, account: account, supportsFast: supportsFast)
    }

    static func thinking(_ effort: String) -> Open<ThinkingLevel> { Open(rawValue: effort == "none" ? "off" : effort) }
    static func effort(_ level: ThinkingLevel) -> String { level == .off ? "none" : level.rawValue }

    static func failure(of turn: JSONValue?) -> String {
        let message = [turn?["error"]?["message"]?.string, turn?["error"]?["additionalDetails"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
        // 种类（`codexErrorInfo`）是一个词，或以它为键、带着状态码的一项
        let info = turn?["error"]?["codexErrorInfo"], named = info?.object?.first
        return ErrorSummary.raw(
            type: info?.string ?? named?.key, status: named?.value["httpStatusCode"]?.int,
            message: message.isEmpty ? String(localized: "Codex 这一轮失败了") : message.joined(separator: "\n"))
    }

    @MainActor static func list(_ rpc: CodexRPC, hidden: Bool = false) async throws -> [CodexModel] {
        let listed = try await rpc.call("model/list", hidden ? ["includeHidden": true, "limit": 500] : [:])
        return (listed["data"]?.array ?? []).compactMap { entry in
            guard hidden || entry["hidden"]?.bool != true, let id = entry["id"]?.string else { return nil }
            let efforts = (entry["supportedReasoningEfforts"]?.array ?? []).compactMap { $0["reasoningEffort"]?.string }
            // 没写 inputModalities 的按协议缺省（文字与图片）
            let seesImages = entry["inputModalities"]?.array.map { $0.contains("image") } ?? true
            return CodexModel(
                id: id, name: entry["displayName"]?.string ?? id, efforts: efforts.compactMap { thinking($0).known }, seesImages: seesImages,
                supportsFast: entry["serviceTiers"]?.array?.contains { $0["id"]?.string == "priority" } == true,
                isDefault: entry["isDefault"]?.bool == true)
        }
    }
}
#endif
