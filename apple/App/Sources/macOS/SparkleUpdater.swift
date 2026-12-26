#if os(macOS)
import AppKit
import Sparkle

/// Sparkle 只管查、下、核签名、换包；它在 App 里的窗一个都不出，要问人的（`SPUUserDriver`）由这里照 `pass` 答，界面全在 `UpdateService`。
/// 下好、解好包后留一个安装器等 App 退出时装，这一趟随即结束。
/// 之后 Sparkle 只会接着装手上那版，不再看更新源；测试版一天几版，点"重启更新"装上的就总是旧的。
/// 所以每次接到手上那版时自己看一眼更新源（`outdated`），有更新的就弃掉它、从头再来一趟；
/// 隔多久接一次由 Info.plist 的 `SUScheduledImpatientCheckInterval` 定（Sparkle 默认一周）。
final class SparkleUpdater: NSObject, AppUpdater, SPUUpdaterDelegate, SPUUserDriver {
    /// 一趟是谁要的：Sparkle 定时的与顺带看一眼的、不等分批推送的、点了装的
    private enum Pass: Comparable { case background, early, install }

    weak var events: UpdaterEvents?
    private var updater: SPUUpdater!
    private var pass = Pass.background
    /// 还欠的一趟，等 Sparkle 空下来走
    private var next: Pass?
    private var idling: NSKeyValueObservation?
    private var download: (version: AppVersion, expected: UInt64, received: UInt64)?

    override init() {
        super.init()
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        idling = updater.observe(\.sessionInProgress) { [weak self] _, _ in Task { @MainActor in self?.settle() } }
        do { try updater.start() } catch { AppServices.log.fault("更新器没起来：\(String(describing: error), privacy: .public)") }
    }

    /// Sparkle 分成查、下两个偏好，关了查就不下
    var automatic: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set {
            updater.automaticallyChecksForUpdates = newValue
            updater.automaticallyDownloadsUpdates = newValue
        }
    }

    func check(early: Bool) { run(early ? .early : .background) }

    func install() { run(.install) }

    /// Sparkle 正走着一趟、或在排下一次时，再叫它不会答：正走着的这一趟就照新的要求走，之后再补一趟
    private func run(_ asked: Pass) {
        let wanted = max(asked, next ?? asked)
        pass = max(pass, wanted)
        next = updater.sessionInProgress ? wanted : nil
        guard next == nil else { return }
        if pass == .background { updater.checkForUpdatesInBackground() } else { updater.checkForUpdates() }
    }

    private func settle() {
        if let next, !updater.sessionInProgress { run(next) }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) { pass = .background }

    /// 偏好 `betaUpdates` 开着才收测试通道（appcast 里 `sparkle:channel` 为 beta 的条目，sparkle.sh 写的频道名）；每次查都问，改了不用重启。
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UserDefaults.standard.bool(forKey: "betaUpdates") ? ["beta"] : []
    }

    private static func version(_ item: SUAppcastItem) -> AppVersion {
        AppVersion(short: item.displayVersionString, build: item.versionString, notes: item.itemDescription)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws { events?.checking() }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        events?.latest(phased: (error as NSError).userInfo[SPUNoUpdateFoundUserInitiatedKey] as? Bool != true)
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        switch (error as NSError).code {
        // 没有新版也走这里，已由 updaterDidNotFindUpdate 答过
        case Int(SUError.noUpdateError.rawValue): break
        // 刚弃掉的那版，它的安装器还没退干净
        case Int(SUError.resumeAppcastError.rawValue): next = pass
        default: events?.failed(error.localizedDescription, installing: pass == .install)
        }
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = Self.version(item)
        download = (version, 0, 0)
        Task {
            // 手上这版旧了，弃掉；不会接着去下新的时留着它
            if state.stage != .notDownloaded, pass == .install || automatic, await outdated(item) {
                next = pass
                return reply(.skip)
            }
            if state.stage == .installing { return reply(relaunches(version) ? .install : .dismiss) }
            if pass == .install || (automatic && state.stage == .notDownloaded) { return reply(.install) }
            events?.found(version)
            reply(.dismiss)
        }
    }

    /// 手上这版下好了：点了装、也没有要等的会话就现在重启，否则安装器留着，退出时装
    private func relaunches(_ version: AppVersion) -> Bool {
        if pass == .install { return events?.relaunching(version) == true }
        events?.ready(version)
        return false
    }

    /// 看更新源总共等十秒：点了"重启更新"的人在等着，慢得拿不全就先装手上这版
    private static let feeds: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()

    /// 更新源里有没有这台此刻拿得到、比手上这版新的。只决定要不要弃掉它重查，装哪一版仍由 Sparkle 挑；更新源连不上时当没有。
    /// 正式版按天分批推（sparkle.sh 的 phased rollout），后台查时轮到这台才看得到：没点装时分批的不算数，免得弃了手上的、新的又没下成。
    private func outdated(_ item: SUAppcastItem) async -> Bool {
        guard let feed = updater.feedURL, let (data, _) = try? await Self.feeds.data(from: feed),
              let document = try? XMLDocument(data: data), let offers = try? document.nodes(forXPath: "//item") else { return false }
        let compare = SUStandardVersionComparator.default.compareVersion, channels = allowedChannels(for: updater)
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return offers.contains { offer in
            func field(_ name: String) -> String? { (try? offer.nodes(forXPath: "sparkle:\(name)"))?.first?.stringValue }
            guard let build = field("version"), compare(build, item.versionString) == .orderedDescending else { return false }
            if let channel = field("channel"), !channels.contains(channel) { return false }
            if pass != .install, field("phasedRolloutInterval") != nil { return false }
            guard let needs = field("minimumSystemVersion") else { return true }
            return compare("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)", needs) != .orderedAscending
        }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        download = (Self.version(item), 0, 0)
        events?.downloading(Self.version(item), fraction: pass == .install ? 0 : nil)
    }

    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        events?.failed(error.localizedDescription, installing: pass == .install)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) { download?.expected = expectedContentLength }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard let was = download, was.expected > 0 else { return }
        let received = was.received + length
        download?.received = received
        // 一块几十 KB，几千块：只在换了一个百分点时报
        guard pass == .install, received * 100 / was.expected != was.received * 100 / was.expected else { return }
        events?.downloading(was.version, fraction: min(1, Double(received) / Double(was.expected)))
    }

    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) { events?.preparing(Self.version(item)) }

    /// 后台静默下好了。下着的时候点了装的，由接着补的那一趟重启
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        if pass != .install { events?.ready(Self.version(item)) }
        return false
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let version = download?.version, relaunches(version) { reply(.install) } else { reply(.dismiss) }
    }

    /// 换包准备好了，安装器在等 App 退出。它会发一个退出事件来，偶尔送不到（实测约百分之一，之后就一直等着），所以自己退。
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        if !applicationTerminated { NSApp.terminate(nil) }
    }

    // 其余要问人、要显示的几处：没有窗，照走
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func dismissUpdateInstallation() {}
}
#endif
