import CueStore
import Foundation

nonisolated struct QuotaMeter: Equatable {
    struct Window: Equatable, Identifiable {
        /// 格子右侧那一个时刻：照当前速度撑不到重置写几时用完，已用完写几时回来，其余写几时重置
        enum Due: Equatable {
            case runsOut(String), returns(String), resets(String)
        }

        let name: String
        let model: String?
        let seconds: Int
        let left: Double
        let due: Due
        let level: UsageLevel
        let id: QuotaWindow.ID
        let spoken: String

        var percent: String { Self.percent(left) }
        var points: Int { Int((left * 100).rounded(.toNearestOrAwayFromZero)) }
        private static func percent(_ left: Double) -> String {
            left.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .toNearestOrAwayFromZero))
        }
        var isScoped: Bool { model != nil }

        init(_ window: QuotaWindow, at now: Date) {
            model = window.model
            seconds = window.seconds
            name = [window.model, QuotaMeter.windowName(seconds: window.seconds)].compactMap { $0 }.joined(separator: " ")
            let used = window.used(at: now)
            left = 1 - used
            level = UsageLevel(used: used)
            id = window.id
            let reset = QuotaMeter.moment(window.resetsAt, now: now), exhaustion = window.exhaustion(at: now)
            due = if left <= 0 { .returns(QuotaMeter.moment(window.resetsAt, now: now, .returns)) }
                else if let exhaustion { .runsOut(QuotaMeter.moment(exhaustion, now: now, .runsOut)) }
                else { .resets(reset) }
            spoken = Dotted(String(localized: "\(name)剩 \(Self.percent(left))"), String(localized: "\(reset) 重置"), exhaustion.map { String(localized: "照这速度\(QuotaMeter.moment($0, now: now, .runsOut))") }).spoken
        }
    }

    let provider: String
    let id: UUID
    let message: String?
    let usageURL: URL?
    let account: String
    let product: String
    let identity: String?
    let source: String?
    /// Pi 看到的号写“Pi”：同一个产品名有几行时，没有账号名可写的 Pi 的行靠它与那一家自己报的分开（两边证明不了是同一个号，各出一行）
    let via: String?
    var shownIdentity: String?
    let status: Status?
    let owes: Bool

    enum Status: Equatable {
        case stale(Date), failed, expired, unobserved, unsupported
    }
    let windows: [Window]
    let balance: String?
    let plan: String?
    let values: [QuotaDetails.Value]
    let updatedAt: Date?

    init(_ quota: AccountQuota, at now: Date, source: String? = nil) {
        provider = quota.provider
        id = quota.id
        account = Dotted(quota.account?.label(provider: quota.provider) ?? Provider(id: quota.provider).account, source).visible
        (product, identity) = Self.names(quota)
        self.source = source
        via = quota.account?.source == nil && quota.reporter == .pi ? AgentKind.pi.name : nil
        usageURL = quota.account?.usageURL(provider: quota.provider)
        status = switch quota.reading(at: now) {
        case .observed: quota.isStale(at: now) ? quota.observedAt.map(Status.stale) : nil
        case .unsupported: .unsupported
        case .unobserved: .unobserved
        case .failed: .failed
        case .expired: .expired
        }
        message = switch quota.reading(at: now) {
        case .observed: quota.account?.source != nil && quota.isStale(at: now) ? String(localized: "上次观测，等待更新") : nil
        case .unsupported: usageURL != nil ? String(localized: "ChatGPT 暂不提供额度数据") : String(localized: "此授权不提供额度或余额查询")
        case .unobserved: quota.details?.kind == "balance" ? String(localized: "余额未知，等待新观测") : String(localized: "尚未观测到额度")
        case .failed: quota.details?.kind == "balance" ? String(localized: "余额查询失败") : String(localized: "额度查询失败")
        case .expired: String(localized: "额度观测已过期，等待更新")
        }
        windows = quota.windows.map { Window($0, at: now) }.filter { !$0.isScoped || $0.level != .roomy }
        balance = quota.account?.scope != nil && quota.observedAt != nil ? quota.details?.balance : nil
        owes = balance.map(Self.negative) ?? false
        plan = quota.details?.plan
        values = quota.reading(at: now) == .observed ? quota.details?.values ?? [] : []
        updatedAt = quota.observedAt
    }

    static func names(_ quota: AccountQuota) -> (product: String, identity: String?) {
        guard quota.account?.source != nil, let name = quota.account?.name else {
            return (quota.account?.label(provider: quota.provider) ?? Provider(id: quota.provider).account, nil)
        }
        let parts = name.components(separatedBy: " / ").dropFirst()
        return (parts.first ?? name, parts.count > 1 ? parts.dropFirst().joined(separator: " / ") : nil)
    }

    /// 额度在各处的先后只在这里定：有墨块的号在前、只有读数的排最后；同一类里有会话在用的在前，其余按卡着的窗口剩得少的在前，再按名字、Mac、记录稳定下来。
    static func ordered(_ quotas: [AccountQuota], inUse: Set<UUID>, at now: Date) -> [AccountQuota] {
        quotas.map { quota in
            let tightest = quota.windows.isEmpty ? nil : quota.binding(at: now).map { 1 - $0.used(at: now) } ?? quota.windows.map { 1 - $0.used(at: now) }.min()
            return (gauged: !(quota.windows.isEmpty && quota.details?.hasReading == true), used: inUse.contains(quota.id), left: tightest ?? 2, names: names(quota), quota: quota)
        }.sorted { a, b in
            if a.gauged != b.gauged { return a.gauged }
            if a.used != b.used { return a.used }
            if a.left != b.left { return a.left < b.left }
            for (x, y) in [(a.names.product, b.names.product), (a.names.identity ?? "", b.names.identity ?? ""), (a.quota.hostID, b.quota.hostID)] where x != y {
                return x.localizedStandardCompare(y) == .orderedAscending
            }
            return a.quota.id.uuidString < b.quota.id.uuidString
        }.map(\.quota)
    }

    /// 收起时那颗钮上每家一段：这家在用的号里卡着的窗口最紧的那个，这家没有在用的号就取全部号里最紧的；家的先后照 `ordered`。
    typealias Glance = (provider: String, window: Window)

    static func glance(_ quotas: [AccountQuota], inUse: Set<UUID>, at now: Date) -> [Glance] {
        var picked: [(provider: String, window: Window, used: Bool)] = []
        for quota in ordered(quotas, inUse: inUse, at: now) {
            guard let binding = quota.binding(at: now) else { continue }
            let window = Window(binding, at: now), used = inUse.contains(quota.id)
            if let index = picked.firstIndex(where: { $0.provider == quota.provider }) {
                if !picked[index].used && used || picked[index].used == used && window.left < picked[index].window.left { picked[index] = (quota.provider, window, used) }
            } else {
                picked.append((quota.provider, window, used))
            }
        }
        return picked.map { ($0.provider, $0.window) }
    }

    private static func negative(_ text: String) -> Bool {
        zip(text, text.dropFirst()).contains { ($0 == "-" || $0 == "\u{2212}") && $1.isNumber }
    }

    static func all(_ quotas: [AccountQuota], at now: Date) -> [Self] {
        var meters = labeled(quotas, at: now)
        for (_, indices) in Dictionary(grouping: meters.indices, by: { meters[$0].product }) where indices.count > 1 {
            let short = indices.map { meters[$0].identity.map { $0.split(separator: "@").first.map(String.init) ?? $0 } }
            let unique = Set(short.compactMap { $0 }).count == short.count
            for (index, name) in zip(indices, short) { meters[index].shownIdentity = (unique ? name : meters[index].identity) ?? meters[index].via }
        }
        return meters
    }

    private static func labeled(_ quotas: [AccountQuota], at now: Date) -> [Self] {
        let gateways = quotas.filter { $0.account?.source != nil }
        let hosts = Array(Set(gateways.map(\.hostID))).sorted()
        let sources = Dictionary(grouping: gateways, by: \.hostID).mapValues { Array(Set($0.compactMap { $0.account?.source })).sorted() }
        let multiple = sources.values.reduce(0) { $0 + $1.count } > 1
        return quotas.map { quota in
            guard multiple, let source = quota.account?.source, let own = sources[quota.hostID], let index = own.firstIndex(of: source) else {
                return Self(quota, at: now)
            }
            var mac: String?
            if hosts.count > 1 {
                let sameName = Set(gateways.filter { $0.macName == quota.macName }.map(\.hostID)).sorted()
                mac = sameName.count > 1 ? "\(quota.macName) \(sameName.firstIndex(of: quota.hostID)! + 1)" : quota.macName
            }
            let gateway = own.count > 1 ? String(localized: "网关 \(index + 1)") : nil
            return Self(quota, at: now, source: Dotted(mac, gateway).visible)
        }
    }

    var isCertain: Bool { status == nil }
    var readingOnly: Bool { windows.isEmpty && (balance != nil || !values.isEmpty) }
    var isRoomy: Bool { isCertain && balance == nil && values.isEmpty && !windows.isEmpty && windows.allSatisfy { $0.level == .roomy } }

    var menuTitle: Dotted { Dotted([account] + [balance].compactMap { $0 } + (message.map { [$0] } ?? windows.map { String(localized: "\($0.name)剩 \($0.percent)") })) }

    var spoken: String { Dotted([account] + [balance].compactMap { $0 } + (message.map { [$0] } ?? windows.map(\.spoken))).spoken }

    enum Event { case resets, runsOut, returns }

    /// 额度里的时刻只有一种写法：当天写 24 小时制的钟点，其它天写星期几与几点
    static func moment(_ date: Date, now: Date, _ event: Event = .resets) -> String {
        let calendar = Calendar.current, hour = calendar.component(.hour, from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            let clock = String(format: "%02d:%02d", hour, calendar.component(.minute, from: date))
            return switch event {
            case .resets: clock
            case .runsOut: String(localized: "\(clock) 用完")
            case .returns: String(localized: "\(clock) 回来")
            }
        }
        let day = date.formatted(.dateTime.weekday(.abbreviated))
        return switch event {
        case .resets: String(localized: "\(day) \(hour) 点")
        case .runsOut: String(localized: "\(day) \(hour) 点用完")
        case .returns: String(localized: "\(day) \(hour) 点回来")
        }
    }

    static func windowName(seconds: Int) -> String {
        switch seconds {
        case QuotaWindow.week: String(localized: "本周")
        case let s where s % 86_400 == 0: String(localized: "\(s / 86_400) 天")
        default: String(localized: "\(Int((Double(seconds) / 3_600).rounded())) 小时")
        }
    }
}

extension [AccountQuota] {
    nonisolated func nextReset(after now: Date) -> Date? {
        let resets = flatMap(\.windows).map(\.resetsAt) + flatMap { $0.details?.values.compactMap(\.resetsAt) ?? [] }
        let stale = compactMap { $0.observedAt?.addingTimeInterval(AccountQuota.staleAfter) }
        return (resets + stale).filter { $0 > now }.min()
    }
}
