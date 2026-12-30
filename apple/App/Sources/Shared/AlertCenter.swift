import CueStore
import CueSync
import Observation
import QuartzCore
import UserNotifications
#if os(iOS)
import UIKit
#endif

/// 点开的通知按种类路由（`AlertRoute`），交给链接同一个入口（`AppServices.pendingDeepLink`）。进程只有一个，由 App 代理持有并在启动完成前设为代理，冷启动时点开的通知才不会丢。
/// 提示到不到你只有一条规则（`CueStore.reach`）；手机自己前台收到推送时再按本机此刻开着哪一页定弹不弹。
/// - iOS：通知都是 CloudKit 订阅在服务端生成的锁屏通知，这里另管远程通知注册（`AlertStatus`）。
/// - Mac：不收推送，通知都是这里发的本地通知（`post`）。
/// - 周额度提醒（`remind`）两端都经 `post` 排成定时本地通知：到点时 App 不必在跑，手机上也不靠推送。
@Observable
final class AlertCenter: NSObject, UNUserNotificationCenterDelegate {
    private var knownAuthorization: UNAuthorizationStatus?
    var authorization: UNAuthorizationStatus { knownAuthorization ?? .notDetermined }
    @ObservationIgnored weak var services: AppServices?
    #if os(macOS)
    @ObservationIgnored weak var workspace: Workspace?
    #endif
    @ObservationIgnored private var badge = 0
    #if os(macOS)
    @ObservationIgnored private var rang = -CFTimeInterval.infinity
    #endif

    var isAuthorized: Bool { authorization == .authorized || authorization == .provisional }

    /// 不碰真实世界的（`LibraryLocation.touchesRealWorld`：测试、验收与装着正式版的 Mac 上的本机构建）默认不要通知权限、不发系统通知、不设角标：这些按 bundle id 记，本机构建各检出共用一个（Mac 上是 `.dev`，见 Signing.xcconfig）；
    /// 没人去点的权限弹窗还会一直留在系统里、盖住之后起的每个实例。Debug 构建给 `-CuePadNotifications YES` 时照常（拿得到权限的起法见 `xc.sh help` 的 run）。
    var delivers: Bool { services.map { $0.location.touchesRealWorld || DebugHooks.notifications } ?? false }

    func refresh() async {
        knownAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        await showBadge()
    }

    /// 经通知中心设，受系统"标记"开关控制，没有通知权限时不设。
    func showBadge(_ count: Int) async {
        badge = count
        guard delivers else { return }
        #if os(iOS)
        if UIApplication.shared.applicationState == .background { return await refresh() }
        #endif
        if knownAuthorization == nil { return await refresh() }
        await showBadge()
    }

    private func showBadge() async {
        guard delivers else { return }
        let center = UNUserNotificationCenter.current()
        guard isAuthorized else { return }
        do {
            try await center.setBadgeCount(badge)
        } catch {
            AppServices.log.error("App 图标角标没能更新：\(String(describing: error), privacy: .public)")
        }
    }

    func requestAuthorization() async {
        guard delivers else { return }
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            AppServices.log.error("通知权限请求失败：\(String(describing: error), privacy: .public)")
        }
        await refresh()
    }

    /// 你刚从这台上交代了话、要等回音：还没问过通知权限就在这时问，问过的（给没给都算）不再问。
    func askForReply() async {
        guard knownAuthorization == .notDetermined else { return }
        await requestAuthorization()
    }

    func receive(_ userInfo: [AnyHashable: Any]) {
        switch AlertRoute(userInfo: userInfo) {
        case .session(let tap): services?.pendingDeepLink = .session(tap.sessionState)
        case .cue: services?.pendingDeepLink = .cueSaid
        case .quota: break
        case nil: return
        }
        #if os(macOS)
        services?.windowShell?.show()
        #endif
    }

    /// 系统回调：必须留在主 actor。async 的 @objc 代理方法由编译器生成转接，在方法所属的 executor 上调系统交来的完成块；
    /// 标成 nonisolated 时完成块在后台线程执行，UIKit 在里面断言主线程，点锁屏通知进 App 即崩溃。
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        receive(response.notification.request.content.userInfo)
    }

    /// 本机提示的唯一出口：Mac 上到不到你不成立时、这份库不发时（`delivers`）什么都不做（不响、不要权限）；没有权限就不弹横幅。
    /// 每种提示一声（`AlertRoute.tone`），三条路都放 App 包里的那一声：Mac 上即时的由 App 自己播（`Sound`），通知不带声音：
    /// 声音与横幅各按各的规则到你（`reach`），系统通知的声音只能跟着横幅走；定时的（额度提醒）到点时 App 不一定在跑、手机上的本地通知，
    /// 声音由系统带；手机的推送由通知扩展换上同一声。
    /// Mac 第一次真要发时征求权限；手机在你启用 Cue 那一下（`AppServices.enableCue`）、或第一次从手机上发话之后（`askForReply`：Cue 多半是在 Mac 上启用的）征求，不在你没在做什么的时候突然弹。给了 `date` 是定时的：到点由系统弹，App 不必在跑；
    /// 同一 `id` 的待发通知原地换掉，已送达的还在通知中心里时系统只换内容、不再响（所以即时的每条标识都不同）。
    func post(_ alert: AlertMessage, id: String = UUID().uuidString, at date: Date? = nil, rings: Bool = true) async {
        #if os(macOS)
        guard let reach = await reach(alert.route) else { return }
        #endif
        guard delivers else {
            return AppServices.log.notice("通知（不碰真实世界，不发）：\(alert.title, privacy: .public)：\(alert.body, privacy: .private)")
        }
        #if os(macOS)
        if date == nil, rings { ring(alert.route.tone) }
        guard reach == .banner else { return }
        if authorization == .notDetermined { await requestAuthorization() }
        #endif
        guard isAuthorized else { return }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        if let subtitle = alert.subtitle { content.subtitle = subtitle }
        content.body = alert.body
        content.userInfo = alert.route.userInfo
        content.threadIdentifier = alert.thread
        #if os(macOS)
        let systemPlays = date != nil
        #else
        let systemPlays = true
        #endif
        if systemPlays, services?.settings.sounds == true { content.sound = UNNotificationSound(named: UNNotificationSoundName(alert.route.tone.file)) }
        let trigger = date.map { UNTimeIntervalNotificationTrigger(timeInterval: $0.timeIntervalSinceNow, repeats: false) }
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        } catch {
            AppServices.log.error("通知没能发出：\(String(describing: error), privacy: .public)")
        }
    }

    #if os(macOS)
    /// 几条一起到只响头一条的：先发的是等你的（`startAlerts`）
    private func ring(_ tone: AlertTone) {
        let now = CACurrentMediaTime()
        guard now - rang > ChangeStage.together else { return }
        rang = now
        services?.settings.play(Sound(tone))
    }
    #endif

    func dismissSeen() async {
        guard delivers, let services else { return }
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().map { (id: $0.request.identifier, userInfo: $0.request.content.userInfo, at: $0.date) }
        do {
            let seen = try await Self.seen(delivered, in: services.store)
            if !seen.isEmpty { center.removeDeliveredNotifications(withIdentifiers: seen) }
        } catch {
            AppServices.log.error("看过的通知没能收掉：\(error.localizedDescription, privacy: .public)")
        }
    }

    static func seen(_ delivered: [(id: String, userInfo: [AnyHashable: Any], at: Date)], in store: CueStore) async throws -> [String] {
        let notes = delivered.map { (id: $0.id, route: AlertRoute(userInfo: $0.userInfo), at: $0.at) }
        let marks = try await store.sessionMarks()
        let seen = Dictionary(marks.compactMap { id, marks in marks.seen.map { (SessionState.recordID(sessionID: id), $0) } }) { first, _ in first }
        // 先放着的：通知说的那一停他看过了
        let later = Set(try await store.cueTally().waitingWorks.filter(\.later).flatMap(\.sessions).map(\.id))
        let read = try await store.cueRead(among: notes.compactMap { if case .cue(let message)? = $0.route { message } else { nil } })
        return notes.filter { note in
            switch note.route {
            case .session(let tap): later.contains(tap.sessionState) || seen[tap.sessionState].map { $0 >= note.at } == true
            case .cue(let message): message.map(read.contains) == true
            case .quota, nil: false
            }
        }.map(\.id)
    }

    func remind(_ quotas: [AccountQuota]) async {
        guard delivers else { return }
        let center = UNUserNotificationCenter.current()
        let due = QuotaReminder.due(quotas, at: .now)
        let stale = await center.pendingNotificationRequests().map(\.identifier)
            .filter { id in id.hasPrefix(QuotaReminder.prefix) && !due.contains { $0.id == id } }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        for reminder in due { await post(AlertMessage(reminder), id: reminder.id, at: reminder.fireAt) }
    }

    #if os(iOS)
    func pushed() {
        guard let services else { return }
        Task { await services.syncing.pull() }
    }
    #endif

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard let route = AlertRoute(userInfo: notification.request.content.userInfo) else { return [] }
        #if os(macOS)
        return await present(route)
        #else
        switch route {
        case .quota: return [.banner, .list, .sound]
        case .cue:
            pushed()
            guard let services, !services.viewer.viewing.cue, await services.reach(.cue) != nil else { return [] }
            return [.banner, .list, .sound]
        case .session:
            pushed()
            return []
        }
        #endif
    }

    #if os(iOS)
    enum Registration: Equatable {
        case pending
        case registered
        case failed(String)
    }

    private(set) var registration: Registration = .pending
    @ObservationIgnored private var enabled = false

    func enable() async {
        guard !enabled else { return }
        enabled = true
        await refresh()
        // 无论是否授权都注册：只叫醒 App 拉一次的静默推送（Cue 对你说的话、请求的结果，见 `AlertSubscriptions`）不要通知权限
        UIApplication.shared.registerForRemoteNotifications()
    }

    func registered() { registration = .registered }

    func retryRegistration() {
        guard registration != .registered else { return }
        registration = .pending
        UIApplication.shared.registerForRemoteNotifications()
    }

    func registrationFailed(_ error: any Error) {
        AppServices.log.error("远程通知注册失败：\(String(describing: error), privacy: .public)")
        registration = .failed(error.localizedDescription)
    }
    #endif
}

struct AlertMessage {
    var route: AlertRoute
    var thread: String
    var title: String
    /// 会话做的是一件事里的一步时，那一步（`TaskName.step`）
    var subtitle: String?
    var body: String

    init(_ alert: SessionAlert) {
        let tap = AlertTap(kind: alert.kind, sessionState: alert.session)
        route = .session(tap)
        thread = tap.thread
        subtitle = alert.name.step
        (title, body) = alert.content
    }

    init(cue message: UUID, title: String, body: String) {
        route = .cue(message)
        thread = "cue"
        (self.title, self.body) = (title, body)
    }

    init(_ reminder: QuotaReminder) {
        route = .quota
        thread = QuotaReminder.prefix
        (title, body) = (reminder.title, reminder.body)
    }
}

nonisolated enum AlertRoute: Equatable {
    case session(AlertTap)
    /// 说的是哪一句；上一版发出、还留在通知中心里的没带
    case cue(UUID?)
    case quota

    var tone: AlertTone { subject?.kind.tone ?? .ask }

    var subject: AlertSubject? {
        switch self {
        case .session(let tap): .session(tap.sessionState, tap.kind)
        case .cue: .cue
        case .quota: nil
        }
    }

    private static let subjectKey = "cuepad.alert", kindKey = "cuepad.alert.kind", recordKey = "cuepad.alert.record"
    private static let cueSubject = "cue", sessionSubject = "session", quotaSubject = "quota"

    var userInfo: [AnyHashable: Any] {
        switch self {
        case .session(let tap): [Self.subjectKey: Self.sessionSubject, Self.kindKey: tap.kind.rawValue, Self.recordKey: tap.sessionState.uuidString]
        case .cue(let message): [Self.subjectKey: Self.cueSubject].merging(message.map { [Self.recordKey: $0.uuidString] } ?? [:]) { $1 }
        case .quota: [Self.subjectKey: Self.quotaSubject]
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        let record = (userInfo[Self.recordKey] as? String).flatMap(UUID.init(uuidString:))
        switch userInfo[Self.subjectKey] as? String {
        case Self.cueSubject: self = .cue(record)
        case Self.quotaSubject: self = .quota
        case Self.sessionSubject:
            guard let kind = (userInfo[Self.kindKey] as? String).flatMap(AlertKind.init(rawValue:)), let record else { return nil }
            self = .session(AlertTap(kind: kind, sessionState: record))
        default:
            switch CloudAlert(userInfo: userInfo) {
            case .session(let tap): self = .session(tap)
            case .cue(let message): self = .cue(message)
            case nil: return nil
            }
        }
    }
}
