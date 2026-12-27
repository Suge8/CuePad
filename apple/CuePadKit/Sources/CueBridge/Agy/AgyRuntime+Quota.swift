#if os(macOS)
import CueStore
import Foundation

/// 额度来自 `agy usage --json`（1.5.22 实测：顶层 `status` 为 `SUCCESS`，`command.data.groups[]` 每组 `buckets[]`，
/// 桶有 `window`、`remaining_fraction`、`reset_time`；没登录时只回一句 "Please sign in…"、退出码 1）。
/// 它不报账号名，记成这台 Mac 上 agy 登着的那一个号（`AgentKind.quotaAccount`，模型也记在它上面）。只认 `weekly` 的桶，别的窗口不猜长度；
/// 组名对不上模型，每组只取周桶、不分模型（一组以上时按已用多到少排，记进库时同一窗口只留第一个，即最紧的那组）。
extension AgyRuntime {
    nonisolated static let account = AgentKind.agy.quotaAccount!
    nonisolated static let quotaProvider = AgentKind.agy.modelProvider!

    public func refreshQuota() async throws {
        let requestedAt = Date.now
        var errors = ""
        do {
            let (executable, arguments, environment) = try await launchable(["usage", "--json"])
            let ran = await ChildProcess.attemptKeepingErrors(executable, arguments, environment: environment, timeout: AgentTimeouts.probe)
            errors = ran.errors
            guard case .finished(let status, let output) = ran.attempt else { throw AgyQuotaError.unreadable(String(localized: "Antigravity 未返回额度")) }
            let windows = try Self.windows(output, status: status)
            bridge.emit(.quota(QuotaReport(provider: Self.quotaProvider, windows: windows, complete: true, account: Self.account, requestedAt: requestedAt)))
        } catch {
            Self.log.error("Antigravity 的额度没读出来：\(String(describing: error), privacy: .public)；错误输出：\(errors, privacy: .public)")
            bridge.emit(.quota(QuotaReport(provider: Self.quotaProvider, windows: [], complete: true, account: Self.account, status: .failed, requestedAt: requestedAt)))
            throw error
        }
    }

    nonisolated static func windows(_ output: String, status: Int32) throws -> [QuotaWindow] {
        guard status == 0, let usage = try? JSONDecoder().decode(JSONValue.self, from: Data(output.utf8)), usage["status"]?.string == "SUCCESS",
              let groups = usage["command"]?["data"]?["groups"]?.array
        else { throw AgyQuotaError.unreadable(output.split(whereSeparator: \.isNewline).first.map(String.init) ?? String(localized: "退出码 \(status)")) }
        let windows = groups.compactMap { group in
            (group["buckets"]?.array ?? []).compactMap(weekly).max { $0.used < $1.used }
        }
        guard !windows.isEmpty else { throw AgyQuotaError.unreadable(String(localized: "没有可识别的周额度")) }
        return windows.sorted { $0.used > $1.used }
    }

    nonisolated private static func weekly(_ bucket: JSONValue) -> QuotaWindow? {
        guard bucket["window"]?.string == "weekly", let remaining = bucket["remaining_fraction"]?.number,
              let reset = bucket["reset_time"]?.string.flatMap(Self.date)
        else { return nil }
        return QuotaWindow(seconds: QuotaWindow.week, used: 1 - remaining, resetsAt: reset)
    }

    /// 带不带毫秒都认：`ISO8601FormatStyle` 一种样式只认其中一种
    nonisolated static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

enum AgyQuotaError: LocalizedError {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let why): String(localized: "Antigravity 的额度读取失败：\(why)")
        }
    }
}
#endif
