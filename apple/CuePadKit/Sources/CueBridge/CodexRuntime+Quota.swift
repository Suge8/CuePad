#if os(macOS)
import CueStore
import Foundation

/// 额度只走 app-server 自己的方法（0.172.0 实测）：主动读 `account/rateLimits/read`，回合中推来 `account/rateLimits/updated`，两者都是 `RateLimitSnapshot`：
/// `primary`、`secondary` 各一个窗口（`usedPercent` 0–100，`windowDurationMins`，`resetsAt` 是 Unix 秒），可能只有一个（pro 当时只有 7 天窗），套餐在 `planType`。
/// 读的回应还带 `accountId`，但别家报不出能对上的账号，所以不用它，记在这台 Mac 上 Codex 登着的号上（`AgentKind.quotaAccount`）。
/// 有托管会话在线就借它的连接读；没有就临时起一个 app-server，握手、读完就停（握手约 0.4 秒、读约 1 秒），不为额度常驻进程。
extension CodexRuntime {
    nonisolated static let quotaAccount = AgentKind.codex.quotaAccount!

    public func refreshQuota() async throws {
        let requestedAt = Date.now
        do {
            let limits: JSONValue
            if let rpc = tracked.values.lazy.compactMap(\.driver.rpc).first(where: { !$0.isClosed }) {
                limits = try await rpc.call("account/rateLimits/read", ["excludeResetCreditDetails": true])
            } else {
                let codex = try await executable()
                let rpc = try await CodexRPC.launch(codex.url, environment: codex.environment, timing: timing)
                defer { Task { await rpc.shutdown() } }
                limits = try await rpc.call("account/rateLimits/read", ["excludeResetCreditDetails": true])
            }
            guard let report = Self.quota(limits["rateLimits"], requestedAt: requestedAt) else { throw CodexQuotaError.unreadable }
            bridge.emit(.quota(report))
        } catch {
            Self.log.error("Codex 的额度没读出来：\(String(describing: error), privacy: .public)")
            bridge.emit(.quota(QuotaReport(provider: CodexModel.provider, windows: [], complete: true, account: Self.quotaAccount, status: .failed, requestedAt: requestedAt)))
            throw error
        }
    }

    /// 推来的额度（`account/rateLimits/updated`）
    func observeQuota(_ params: JSONValue) {
        guard let report = Self.quota(params["rateLimits"], requestedAt: .now) else { return }
        bridge.emit(.quota(report))
    }

    nonisolated static func quota(_ snapshot: JSONValue?, requestedAt: Date) -> QuotaReport? {
        guard let snapshot else { return nil }
        let windows = [snapshot["primary"], snapshot["secondary"]].compactMap { window -> QuotaWindow? in
            guard let window, let used = window["usedPercent"]?.number, let minutes = window["windowDurationMins"]?.int, minutes > 0,
                  let reset = window["resetsAt"]?.number else { return nil }
            return QuotaWindow(seconds: minutes * 60, used: used / 100, resetsAt: Date(timeIntervalSince1970: reset))
        }
        guard !windows.isEmpty else { return nil }
        let plan = snapshot["planType"]?.string.flatMap { $0 == "unknown" ? nil : $0.capitalized }
        return QuotaReport(
            provider: CodexModel.provider, windows: windows, complete: true, account: quotaAccount, observedAt: requestedAt,
            details: plan.map { QuotaDetails(kind: "usage", plan: $0) }, requestedAt: requestedAt)
    }
}

enum CodexQuotaError: LocalizedError {
    case unreadable

    var errorDescription: String? { String(localized: "Codex 没有报出额度窗口") }
}
#endif
