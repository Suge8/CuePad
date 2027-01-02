#if os(iOS)
import AppIntents
import Observation
import UIKit
import UserNotifications

/// 通知代理必须在启动完成前设好，冷启动时点开的通知才不会丢。
/// 进程唯一的资料库与服务（`Launch`）也在这里建：代理随进程建出、早于启动完成，与窗口无关；静默推送把 App 冷启动到后台时
/// 系统不一定建窗口，挂在窗口上的服务就拿不到，推送只能空手返回、让系统把这次唤醒白白挂起。
@Observable
final class IOSAppDelegate: NSObject, UIApplicationDelegate {
    @ObservationIgnored let alerts = AlertCenter()
    private(set) var launch: Launch

    override init() {
        launch = Self.open()
        super.init()
        connect()
    }

    func relaunch() {
        launch = Self.open()
        connect()
    }

    private static func open() -> Launch {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return .testHost }
        return Launch.make { location in
            try location.moveOutOfAppGroup()
            let services = try AppServices(location: location, defaults: location.makeDefaults(), sync: DebugHooks.syncSource)
            services.start()
            services.diagnostics.watchMainThread()
            return services
        }
    }

    private func connect() {
        guard case .ready(let services) = launch else { return }
        alerts.services = services
        services.alerts = alerts
        LaterIntent.run = services.setAside
    }

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = alerts
        // 选区与光标用品牌色：根上的 `tint(palette.ink)` 会传给文字视图，把它们染成墨色；Mac 上系统直接按 AccentColor 画选区
        UITextView.appearance().tintColor = UIColor(resource: .accent)
        UITextField.appearance().tintColor = UIColor(resource: .accent)
        UINavigationBar.linesBackButton()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        alerts.registered()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        alerts.registrationFailed(error)
    }

    /// 要紧的变化的推送（见 `AlertSubscriptions`：静默的与带 content-available 的可见通知，后台也会把 App 叫起来一会儿）：拉到推送说的变化再交还系统
    /// （冷启动时等同步启动完，见 `CloudSync.syncNow`）；交还前当场刷新小组件与角标，拉取失败如实返回。
    /// 回调返回后系统可能挂起，不依赖异步观察；远程实时活动由 Mac 经 APNs 更新，不在此用本地库覆盖。
    /// 用户从后台划掉 App 之后系统不再为后台通知拉起它（被系统回收的照常拉起）：那之后小组件不更新不是这条路坏了。
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard case .ready(let services) = launch else { return .failed }
        return await services.refreshFromPush()
    }
}
#endif
