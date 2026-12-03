#if os(macOS)
import CueStore
import Foundation

/// 额度来自它的 ACP 扩展方法 `_x.ai/billing`（参数 `{}`，不用先开会话）。这个方法不在文档与 `initialize` 的能力里，是对 1.0.92 实测出来的：
/// 回 `{config: {creditUsagePercent, currentPeriod: {type, start, end}, …}, subscription_tier}`，`creditUsagePercent` 是 0–100，起止是 ISO 时刻。
/// 方法改名或换形状就读不出，记成查询失败。`grok usage` 只在它的后台服务路线上给套餐额度，托管走的 stdio 路线上不给。
/// 临时起一个 `grok agent stdio`，握手、读完就停（约 1 秒）；不报账号，记在这台 Mac 上 Grok 登着的号上（`AgentKind.quotaAccount`）。
extension GrokRuntime {
    nonisolated static let quotaAccount = AgentKind.grok.quotaAccount!
    nonisolated static let quotaProvider = AgentKind.grok.modelProvider!

    public func refreshQuota() async throws {
        let requestedAt = Date.now
        do {
            let grok = try await launchable()
            let connection = try await ACPConnection.launch(grok.executable, GrokDialect.arguments, environment: grok.environment)
            defer { Task { await connection.shutdown() } }
            let billing = try await connection.call("_x.ai/billing", [:])
            guard let report = Self.quota(billing, requestedAt: requestedAt) else { throw GrokQuotaError.unreadable }
            bridge.emit(.quota(report))
        } catch {
            bridge.emit(.quota(QuotaReport(provider: Self.quotaProvider, windows: [], complete: true, account: Self.quotaAccount, status: .failed, requestedAt: requestedAt)))
            throw error
        }
    }

    nonisolated static func quota(_ billing: JSONValue, requestedAt: Date) -> QuotaReport? {
        let config = billing["config"], period = config?["currentPeriod"]
        guard let used = config?["creditUsagePercent"]?.number,
              let start = period?["start"]?.string.flatMap(AgyRuntime.date), let end = period?["end"]?.string.flatMap(AgyRuntime.date), end > start
        else { return nil }
        let window = QuotaWindow(seconds: Int(end.timeIntervalSince(start).rounded()), used: used / 100, resetsAt: end)
        let plan = billing["subscription_tier"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        return QuotaReport(
            provider: quotaProvider, windows: [window], complete: true, account: quotaAccount, observedAt: requestedAt,
            details: plan.map { QuotaDetails(kind: "usage", plan: $0) }, requestedAt: requestedAt)
    }
}

enum GrokQuotaError: LocalizedError {
    case unreadable

    var errorDescription: String? { String(localized: "Grok Build 没有报出额度") }
}
#endif
