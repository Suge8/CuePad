#if os(macOS)
import CueStore
import Foundation

/// Claude Code 不读凭证就拿得到的额度只有会话里顺带给的：托管流里的 `rate_limit_event`（官方 SDK 文档的 `SDKRateLimitEvent`），
/// 不另发请求、不耗额度。`rate_limit_info` 里 2.1.321 起 5 小时与本周两个窗口都在 `unifiedWindows`（`utilization` 是 0–1，`resetsAt` 是 Unix 秒）；
/// 更早的每条只说一个窗口（`rateLimitType` 为 `five_hour`/`seven_day`，配顶层的 `utilization`、`resetsAt`）。`rateLimitType` 也是此刻卡着的那个。
/// 字段对着官方文档、2.1.332 程序里的结构与同行（Cindy 的 `claudeSubscriptionUsage.ts`、T3 的 `claudeUsageLimits.ts`）写，2.1.332 登着 Max 订阅实测过（只来了 `seven_day` 一个窗口）。
/// 按模型的周额度只在实验性的 `get_usage` 查询里有，不做；响应头里没有的窗口沿用上次的（`complete` 为 false）。
/// 主动的那一次只跑 `claude auth status --json`（本地、不联网）看登着的是不是 claude.ai 订阅：是就记一行“尚未观测”等会话带回读数，
/// 用 API 密钥或云厂商的记成不提供查询，没登录记成查询失败。
extension ClaudeCodeRuntime {
    nonisolated static let quotaAccount = AgentKind.claudeCode.quotaAccount!

    public func refreshQuota() async throws {
        let requestedAt = Date.now
        let status: QuotaStatus
        var plan: String?
        do {
            guard let claude = await claude() else { throw AgentRuntimeError.notInstalled(.claudeCode) }
            let environment = await locate().environment(launching: claude, overrides: paths.launchEnvironment(of: .claudeCode))
            let ran = await ChildProcess.attemptKeepingErrors(claude, ["auth", "status", "--json"], environment: environment, timeout: AgentTimeouts.probe)
            guard case .finished(_, let output) = ran.attempt, let auth = JSONValue.parse(Data(output.utf8)) else {
                throw ClaudeQuotaError.unreadable(ran.errors.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            }
            guard auth["loggedIn"]?.bool == true else { throw ClaudeQuotaError.signedOut }
            status = auth["authMethod"]?.string == "claude.ai" ? .unobserved : .unsupported
            // `planTier` 是 `max_20x` 这样的（2.1.332 实测），写成“Max 20x”
            plan = (auth["planTier"]?.string ?? auth["subscriptionType"]?.string).map { tier in
                let words = tier.split(separator: "_")
                return (words.prefix(1).map(\.capitalized) + words.dropFirst().map(String.init)).joined(separator: " ")
            }
        } catch {
            bridge.emit(.quota(QuotaReport(provider: ClaudeCode.provider, windows: [], complete: true, account: Self.quotaAccount, status: .failed, requestedAt: requestedAt)))
            throw error
        }
        bridge.emit(.quota(QuotaReport(
            provider: ClaudeCode.provider, windows: [], complete: false, account: Self.quotaAccount, status: status,
            details: plan.map { QuotaDetails(kind: "usage", plan: $0) }, requestedAt: requestedAt)))
    }
}

extension ClaudeCode {
    static func quota(_ event: JSONValue, at now: Date = .now) -> QuotaReport? {
        guard let info = event["rate_limit_info"] else { return nil }
        let claimed = info["rateLimitType"]?.string
        let spans = [("five_hour", 5 * 3_600), ("seven_day", QuotaWindow.week)]
        let windows = spans.compactMap { name, seconds -> QuotaWindow? in
            let entry = info["unifiedWindows"]?[name] ?? (claimed == name ? info : nil)
            guard let used = entry?["utilization"]?.number, let reset = entry?["resetsAt"]?.number, reset > 0 else { return nil }
            return QuotaWindow(
                seconds: seconds, used: used > 1 ? used / 100 : used, resetsAt: Date(timeIntervalSince1970: reset > 1e12 ? reset / 1000 : reset),
                isBinding: claimed == name)
        }
        guard !windows.isEmpty else { return nil }
        return QuotaReport(provider: provider, windows: windows, complete: false, account: ClaudeCodeRuntime.quotaAccount, observedAt: now, requestedAt: now)
    }
}

enum ClaudeQuotaError: LocalizedError {
    case unreadable(String)
    case signedOut

    var errorDescription: String? {
        switch self {
        case .unreadable(let why): String(localized: "Claude Code 的登录状态没读出来：\(why)")
        case .signedOut: String(localized: "Claude Code 没有登录")
        }
    }
}
#endif
