#if os(macOS)
import CueStore
import CueText
import Foundation

/// Pi 上报的模型调用错误（`error` 状态的原文）的人话摘要。Pi 只给出一段文字——常见是
/// "状态码 + 提供方的 JSON 错误体"，也可能是网络库的报错——这里提取状态码与提供方的错误类型、消息并归类。
public struct ErrorSummary: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case authentication
        /// 额度、余额、订阅用量用完（按消息内容识别，不论状态码：Anthropic 的用量上限与余额不足都是 400）
        case quota
        case rateLimited
        case rejected
        case server
        case network
        case modelUnavailable
        case outputTooLong
        case other
    }

    public let kind: Kind
    private let status: Int?
    private let providerMessage: String?
    private let raw: String

    private static let firstLineLimit = 120

    public init(_ raw: String) {
        self.raw = raw
        status = Self.status(in: raw)
        let error = Self.providerError(in: raw)
        providerMessage = error.message
        kind = Self.kind(status: status, type: error.type, text: raw.lowercased())
    }

    public var title: String { shownTitle.text }

    public var shownTitle: ShownText {
        func coded(_ text: ShownText) -> ShownText { status.map { ShownText("\(text.embedded)（\($0)）") } ?? text }
        return switch kind {
        case .authentication: coded(ShownText("认证失败，检查 API 密钥或重新登录"))
        case .quota: ShownText("达到用量限制")
        case .rateLimited: ShownText("请求太频繁，稍后再试")
        case .rejected: coded(ShownText("模型拒绝了请求"))
        case .server: coded(ShownText("模型服务繁忙或出错，稍后再试"))
        case .network: ShownText("网络连接中断")
        case .modelUnavailable: ShownText("模型不存在或没有权限")
        case .outputTooLong: ShownText("回答未完成：达到输出长度上限")
        case .other: status == nil ? .verbatim(Self.firstLine(of: raw)) : coded(ShownText("模型调用出错"))
        }
    }

    public var failure: FailureKind {
        switch kind {
        case .authentication: .login
        case .quota: .quota
        case .rateLimited, .server, .network: .network
        case .outputTooLong: .truncated
        case .rejected, .modelUnavailable, .other: .other
        }
    }

    /// 提供方或 Agent 明说这个模型用不了（不存在、找不到、这个账号用不了）：原文点了这个模型，并且是 404、归为模型用不了的错，
    /// 或带着不认这个模型的说法。只点了名的 400 不算：强度取值、参数、输出上限、上下文超长的错也会点模型名
    /// （OpenAI "'minimal' is not supported with the 'X' model"、xAI "Model X does not support parameter…"、
    /// Anthropic "max_tokens: … for X"），该改的不是模型。就地换模型（Claude Code 的 set_model）、起大脑（Pi 报错退出）、回合里的出错都按这一处认。
    /// 各家说法（实测）：Claude Code "Model 'X' not found / isn't available for your account"、回合里 "issue with the selected model (X)… may not have access"；
    /// OpenAI 式提供方 "The model `X` does not exist or you do not have access to it."；Codex 用 ChatGPT 账号 "The 'X' model is not supported…"；
    /// DeepSeek 兼容网关 "…but you passed X"；OpenRouter "No endpoints found for X."（这个模型对这个账号现在没有可用通道）；Pi 起不来时 `Model "X" not found`。不点名时只认明说模型不存在的（DeepSeek 官方 "Model Not Exist"）。
    public func refuses(model ref: String) -> Bool {
        guard [.modelUnavailable, .rejected, .other].contains(kind) else { return false }
        let text = raw.lowercased(), ref = ref.lowercased()
        // 不点名、只说模型不存在的：DeepSeek 官方（dsh 连的就是它）回 400 "Model Not Exist"。后面跟冒号的点的是哪个模型
        // （"Model not found: <别的模型>"，如辅助模型），是不是他选的这个交给下面点名的那条认
        if text.contains(/\bmodel (does )?not exist\b(?!\s*:)|\bmodel not found\b(?!\s*:)|\bno such model\b(?!\s*:)/) { return true }
        let id = ref.split(separator: "/").last.map(String.init) ?? ref
        guard !id.isEmpty, text.contains(ref) || text.contains(id) else { return false }
        // Codex、Grok 把状态码写成 "unexpected status 404 Not Found" / "status 404"
        let status = status ?? text.firstMatch(of: /status (\d{3})\b/).flatMap { Int($0.1) }
        return kind == .modelUnavailable || status == 404
            || ["not found", "does not exist", "have access", "isn't available for your account", "not available for your account",
                "model is not supported", "unsupported model", "unknown model", "invalid model", "restricted by your organization", "but you passed",
                "no endpoints found for"]
                .contains { text.contains($0) }
    }

    public var line: String {
        if kind == .quota, let providerMessage { return providerMessage }
        return [title, providerMessage].compactMap { $0 }.joined(separator: "：")
    }

    /// 开头的 `400 …` / `400: …`，Claude Code 的 `API Error: 400 …`（前面可能还有一句，如 `Failed to authenticate. API Error: 401 …`），或 `(400)`。
    private static func status(in raw: String) -> Int? {
        let match = raw.firstMatch(of: /^\s*(\d{3})\b/) ?? raw.firstMatch(of: /API Error:\s*(\d{3})\b/) ?? raw.firstMatch(of: /\((\d{3})\)/)
        return match.flatMap { Int($0.1) }.flatMap { (100...599).contains($0) ? $0 : nil }
    }

    private static func providerError(in raw: String) -> (type: String?, message: String?) {
        guard let start = raw.firstIndex(of: "{"),
              let object = try? JSONSerialization.jsonObject(with: Data(raw[start...].utf8)) as? [String: Any]
        else { return (nil, nil) }
        let error = object["error"] as? [String: Any] ?? object
        let type = error["type"] as? String ?? error["code"] as? String
        return (type, error["message"] as? String)
    }

    private static let claudeCodes: [String: Kind] = [
        "rate_limit": .rateLimited, "overloaded": .server, "server_error": .server,
        "authentication_failed": .authentication, "oauth_org_not_allowed": .authentication, "account_on_hold": .authentication,
        "cloud_credential_error": .authentication, "billing_error": .quota, "invalid_request": .rejected,
        "model_not_found": .modelUnavailable, "max_output_tokens": .outputTooLong,
    ]

    private static func kind(status: Int?, type: String?, text: String) -> Kind {
        let type = type?.lowercased() ?? ""
        if let kind = claudeCodes[type] { return kind }
        if text == "max_output_tokens" { return .outputTooLong }
        if status == 401 || type == "authentication_error"
            || text.contains(/invalid.?(x-)?api.?key|unauthorized/) { return .authentication }
        // 额度类的各家说法：OpenAI `insufficient_quota`、Anthropic "usage limits" / "credit balance is too low" /
        // 订阅的 "extra usage"、Codex/ChatGPT 订阅 `usage_limit_reached` / "usage limit" /
        // `subscription_sharing_usage_limit_exceeded`、OpenRouter "Insufficient credits"，
        // 网关的 "Insufficient account balance"，以及 Pi 自己判为不可重试额度上限的说法（packages/ai/src/utils/retry.ts：available balance、quota exceeded、billing、out of budget）
        if status == 402
            || text.contains(/insufficient[_ ]?(quota|credits|funds|balance)|insufficient\b.*\bbalance|current quota|quota[_ ]?exceeded|credit balance|extra usage|usage[_ ]?limit|usage_not_included|available balance|billing|out of budget/) {
            return .quota
        }
        if status == 429 || type == "rate_limit_error" || text.contains(/rate.?limit|too many requests/) { return .rateLimited }
        if status.map({ (500...599).contains($0) }) == true || type == "overloaded_error" { return .server }
        if status == 400 || status == 403 || ["invalid_request_error", "permission_error"].contains(type) { return .rejected }
        if status == nil,
           text.contains(/connection (error|refused|reset|lost)|fetch failed|network.?error|econnreset|enotfound|eai_again|getaddrinfo|socket hang up|timed? ?out|terminated/) {
            return .network
        }
        return .other
    }

    private static func firstLine(of raw: String) -> String {
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let text = (line.firstIndex(of: "{").map { String(line[..<$0]) } ?? line).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return String(localized: "模型调用出错") }
        return text.clipped(firstLineLimit)
    }
}
#endif
