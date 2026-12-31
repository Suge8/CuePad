#if os(macOS)
import CueStore
import CueText
import Foundation

/// Pi 上报的模型调用错误（`error` 状态的原文）的人话摘要。Pi 只给出一段文字——常见是
/// 各家报的错归成哪一类（`Fault.Kind`），全 App 只在这里认。报错是一段字："状态码 + 提供方的 JSON 错误体"、网络库的报错，或 Agent 自己的一句话。
/// 先认原话、认不出才看状态码：中转与 Agent 常把登录失效、额度用完包成 502、429、500，外面那层码说的不是真正的缘故。
/// 规则从上往下，头一条对上的算数，次序就是哪种说法更确定。说法出自本机真实报错与各家源码（用例在 `ErrorSummaryTests`）。
public struct ErrorSummary: Sendable, Equatable {
    public let kind: Fault.Kind
    /// 提供方的原话，没有另说的就是整段报错；`max_output_tokens` 这类只是代号的没有
    public let message: String?
    private let status: Int?
    private let raw: String

    public init(_ raw: String) {
        self.raw = raw
        status = Self.status(in: raw)
        kind = Self.kind(of: raw.lowercased(), status: status)
        message = kind == .truncated ? nil : Self.message(in: raw)
    }

    /// 另外报着类型、状态码的几家，照提供方错误体的样子拼成一段：类型也是认得出的原话。
    static func raw(type: String?, status: Int? = nil, details: String? = nil, message: String?) -> String {
        let body: JSONValue = ["error": ["type": type.map(JSONValue.string) ?? .null, "message": message.map(JSONValue.string) ?? .null]]
        return [status.map(String.init), details, String(decoding: body.data, as: UTF8.self)].compactMap { $0 }.joined(separator: " ")
    }

    /// 断在哪：哪家 Agent、用着哪个模型时报的错；`at` 是停下的时刻，"还有几分钟恢复" 从它算起。
    public func fault(agent: AgentKind, model: ModelOption?, at: Date) -> Fault {
        let key = model?.key, relayed = [raw, key?.provider ?? ""].contains { $0.localizedCaseInsensitiveContains(Self.magpie) }
        let vendor = key.flatMap { $0.id.contains("/") ? $0.id.split(separator: "/").first.map(String.init) : nil }
        let gateway = model?.account?.source != nil || relayed ? Self.magpie : nil
        let source = Fault.Source(agent: agent, provider: (gateway == nil ? nil : vendor) ?? key?.provider ?? agent.rawValue, gateway: gateway)
        return Fault(kind, at: source, until: kind == .quota ? ResetTime.find(in: raw, after: at) : nil)
    }

    private static let magpie = "magpie"

    private static let rules: [(Fault.Kind, String)] = [
        // 断在换令牌、签名那一步的不是登录没了
        (.busy, #"oauth.*(timeout|timed out)|token signing is temporarily"#),
        (.truncated, #"^max_output_tokens$|"max_output_tokens""#),
        (.full, #"context.?window|context.?length|prompt is too long|input exceeds|request_too_large|maximum (allowed )?size|image exceeds|cannot exceed \d+mb|room in the model"#),
        (.refused, #"content_filter|usage policy|cyber|biopolicy|safeguard|terms of service|violat|flagged for"#),
        (.model, #"version_too_old|or newer is required|does not support this model"#),
        (.quota, #"额度不足|余额不足|insufficient[_ ]?(quota|credits|funds|balance)|insufficient\b.*\bbalance|usage[_ ]?limit|usage_not_included|hit your .*limit|reached your .*limit|run out of credits|usage credits|extra usage|quota[_ ]?exceeded|current quota|credit balance|available balance|billing|out of budget|spend.?limit"#),
        (.login, #"sign(ing)? in again|not logged in|please run /login|login (expired|reached)|could not (authenticate|be refreshed)|failed to authenticate|authentication[_ ](error|failed)|invalid.?(x-)?api.?key|incorrect api key|no api key|resolve api key|unauthorized|refresh token|oauth refresh failed|token (has been |is |has )?(expired|revoked|invalidated)|invalid authentication|auth_org|oauth_org|account_on_hold|cloud_credential|oauth authentication is currently"#),
        (.model, #"model.*(not exist|not found|isn.t available|not available for|not supported)|selected model|unsupported model|model_?not_?found|unknown model|invalid model|no endpoints found for|restricted by your organization"#),
        (.busy, #"rate.?limit|too many (concurrent )?requests|overload|at capacity|high demand|timed? ?out|timeout|aborted|terminated|stream ended|cut short|without an answer|held this request|unable to (complete|verify)|暂无可用账号|request buffer|websocket closed 1012"#),
        (.offline, #"connect(ion)?\b|connection|socket|network|econn|enotfound|eai_again|getaddrinfo|fetch failed|url or port|transport|\beof\b|certificate|disconnected"#),
        (.busy, #"server.?(had an )?error|internal.?(server|error)|unavailable|bad gateway|gateway time|an error occurred while processing|error 5\d\d|overloaded_error"#),
    ]

    private static func kind(of text: String, status: Int?) -> Fault.Kind {
        if let known = rules.first(where: { text.range(of: $0.1, options: .regularExpression) != nil }) { return known.0 }
        return switch status ?? 0 {
        case 401: .login
        case 402: .quota
        case 413: .full
        case 429, 500...599: .busy
        default: .other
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
        guard kind == .model || kind == .other else { return false }
        let text = raw.lowercased(), ref = ref.lowercased()
        // 不点名、只说模型不存在的：DeepSeek 官方（dsh 连的就是它）回 400 "Model Not Exist"。后面跟冒号的点的是哪个模型
        // （"Model not found: <别的模型>"，如辅助模型），是不是他选的这个交给下面点名的那条认
        if text.contains(/\bmodel (does )?not exist\b(?!\s*:)|\bmodel not found\b(?!\s*:)|\bno such model\b(?!\s*:)/) { return true }
        let id = ref.split(separator: "/").last.map(String.init) ?? ref
        guard !id.isEmpty, text.contains(ref) || text.contains(id) else { return false }
        return kind == .model || status == 404 || ["have access", "but you passed"].contains { text.contains($0) }
    }

    /// 开头的 `400 …` / `400: …`，Claude Code 的 `API Error: 400 …`（前面可能还有一句，如 `Failed to authenticate. API Error: 401 …`），
    /// Codex、Grok 的 "unexpected status 404 Not Found" / "status 404"，或 `(400)`、`(502: …)`。
    private static func status(in raw: String) -> Int? {
        let match = raw.firstMatch(of: /^\s*(\d{3})\b/) ?? raw.firstMatch(of: /API Error:\s*(\d{3})\b/) ?? raw.firstMatch(of: /(?i:status|http) (\d{3})\b/)
            ?? raw.firstMatch(of: /\((\d{3})[):]/)
        return match.flatMap { Int($0.1) }.flatMap { (100...599).contains($0) ? $0 : nil }
    }

    private static let messageLimit = 600

    private static func message(in raw: String) -> String? {
        let text = provided(in: raw) ?? raw.firstMatch(of: /<title>(.*?)<\/title>/).map { String($0.1) } ?? raw
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.clipped(messageLimit)
    }

    private static func provided(in raw: String) -> String? {
        guard let start = raw.firstIndex(of: "{"),
              let object = try? JSONSerialization.jsonObject(with: Data(raw[start...].utf8)) as? [String: Any]
        else { return nil }
        let error = object["error"] as? [String: Any] ?? object
        return error["message"] as? String ?? object["error"] as? String
    }
}

/// 报错里说的额度几点恢复。各家的说法：`"resets_at":1790000000`、"Try again in ~42 min"、"resets Nov 9 at 6am (Asia/Singapore)"、
/// "try again at 6:33 PM"、"not asked again before 14:00 UTC+8"、"regain access on 2026-11-01 at 00:00 UTC"。
enum ResetTime {
    static func find(in raw: String, after now: Date) -> Date? {
        if let at = raw.firstMatch(of: /"resets_at"\s*:\s*(\d{10})\b/).flatMap({ TimeInterval($0.1) }) { return Date(timeIntervalSince1970: at) }
        if let minutes = raw.firstMatch(of: /(?i)again in ~?(\d+) ?min/).flatMap({ TimeInterval($0.1) }) { return now.addingTimeInterval(minutes * 60) }
        return clock(in: raw, after: now)
    }

    /// 只写了几点的，取停下之后头一个那一刻；写了日子没写年的取之后头一个那一天。
    private static func clock(in raw: String, after now: Date) -> Date? {
        let said = /(?i)(?:resets?|again at|again before|access on)\s+(?:(\d{4})-(\d\d)-(\d\d)|([a-z]{3})[a-z]* (\d{1,2}))?(?:,| at)?\s*(\d{1,2})(?::(\d\d))?\s*(am|pm)?\s*\(?([a-z]+\/[a-z_\/]+|utc(?:[+-]\d{1,2})?)?/
        guard let match = raw.firstMatch(of: said), match.7 != nil || match.8 != nil, var hour = Int(match.6) else { return nil }
        if let half = match.8?.lowercased() { hour = hour % 12 + (half == "pm" ? 12 : 0) }
        var calendar = Calendar(identifier: .gregorian)
        if let zone = match.9.flatMap({ zone($0) }) { calendar.timeZone = zone }
        var wanted = DateComponents(hour: hour, minute: match.7.flatMap { Int($0) } ?? 0, second: 0)
        if let month = match.4.flatMap({ months.firstIndex(of: $0.lowercased()) }) { (wanted.month, wanted.day) = (month + 1, match.5.flatMap { Int($0) }) }
        if let year = match.1.flatMap({ Int($0) }) {
            (wanted.year, wanted.month, wanted.day) = (year, match.2.flatMap { Int($0) }, match.3.flatMap { Int($0) })
            return calendar.date(from: wanted)
        }
        return calendar.nextDate(after: now, matching: wanted, matchingPolicy: .nextTime)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func zone(_ name: Substring) -> TimeZone? {
        guard name.lowercased().hasPrefix("utc") else { return TimeZone(identifier: String(name)) }
        return TimeZone(secondsFromGMT: (Int(name.dropFirst(3)) ?? 0) * 3600)
    }
}
#endif
