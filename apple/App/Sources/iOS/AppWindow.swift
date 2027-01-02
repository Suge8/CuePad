#if os(iOS)
import SwiftUI

/// `WindowGroup` 的窗口里只有这一处，界面都在它上面的 `AppWindow` 里。
struct WindowSeat: View {
    let app: IOSAppDelegate
    @State private var scene: UIWindowScene?
    @State private var window: AppWindow?

    var body: some View {
        SceneReader { scene = $0 }
            .onChange(of: scene, initial: true) { _, scene in window = scene.map { AppWindow(app, in: $0) } }
            .onOpenURL { url in if case .ready(let services) = app.launch { services.handle(url: url) } }
    }
}

private struct SceneReader: UIViewRepresentable {
    let found: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> Anchor { Anchor(found) }
    func updateUIView(_ anchor: Anchor, context: Context) {}

    final class Anchor: UIView {
        private let found: (UIWindowScene?) -> Void

        init(_ found: @escaping (UIWindowScene?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            found(window?.windowScene)
        }
    }
}

/// 手机与 iPad 的一扇窗口。界面不放在 `WindowGroup` 自己的窗口里：那里 SwiftUI 把 `scenePhase` 写进环境，回前台时系统还改场景的好几个特征，
/// 哪一个变了，整棵图凡是读环境的（每段字、每颗钮、每块平台视图）都重新核对一遍，画面一点没变，回来一次核对三遍（模拟器上主线程四亿多条指令，空 App 八千万）。
/// 叠一扇自己的窗口，环境里就没有 `scenePhase`，在不在眼前走 `WindowPhase`；特征在这里钉住。
/// 否决过整个换成 UIKit 的场景代理、不要 `App`：系统按会话存着上次用的窗口代理，更新后不再来问、照旧建 SwiftUI 的那个，没有 `App` 时当场崩（"Missing AppGraph"，iOS 27 实测）。
final class AppWindow: UIWindow {
    private let phase: WindowPhase
    private var observers: [any NSObjectProtocol] = []
    /// 设置里选了浅色、深色；跟随系统是 nil
    private var chosen: UIUserInterfaceStyle?

    init(_ app: IOSAppDelegate, in scene: UIWindowScene) {
        phase = WindowPhase(scene.activationState == .background ? .background : scene.activationState == .foregroundActive ? .active : .inactive)
        super.init(windowScene: scene)
        // HDR 的亮度上限随失活、活跃各变一次；App 里没有要显示成 HDR 的东西，一直用活跃时的那个
        scene.traitOverrides[UITraitHDRHeadroomUsageLimit.self] = .inactive
        rootViewController = UIHostingController(rootView: AppRoot(app: app) { [weak self] in self?.wear($0) }.environment(\.windowPhase, phase))
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (AppWindow) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: scene, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            })
        }
        on(UIScene.didEnterBackgroundNotification) { $0.left() }
        on(UIScene.willEnterForegroundNotification) { $0.returning() }
        on(UIScene.didActivateNotification) { $0.activated() }
        on(UIScene.willDeactivateNotification) { $0.enter(.inactive) }
        makeKeyAndVisible()
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// 走的时候钉成此刻的样子，回来再放开：
    /// - 明暗（跟随系统时）：不钉时，系统每次进后台都把场景切到另一种外观拍一张备用快照再切回来，SwiftUI 在后台把整窗按两种外观各重画一遍；
    ///   切回那遍没赶在挂起前画完，或回前台时拿到那张备用快照，就先露出另一种外观再翻回来。代价：挂起期间系统外观真变了，回来时快照还是旧外观，放开后才翻成新的。
    /// - 活跃的样子：系统在走、回来时各来回翻两次（回来时先翻成活跃、约 50 毫秒后又翻回去），到真活跃了才定下，那时放开与钉着的一样。
    private func left() {
        if let scene = windowScene {
            scene.traitOverrides.activeAppearance = scene.traitCollection.activeAppearance
            if chosen == nil { scene.traitOverrides.userInterfaceStyle = scene.traitCollection.userInterfaceStyle }
        }
        enter(.background)
    }

    private func returning() {
        dress()
        enter(.inactive)
    }

    private func activated() {
        windowScene?.traitOverrides.remove(UITraitActiveAppearance.self)
        enter(.active)
    }

    private func enter(_ now: ScenePhase) {
        MainThreadWatch.shared.action("scene \(now)")
        phase.now = now
    }

    private func wear(_ theme: AppSettings.Theme) {
        chosen = switch theme {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
        if chosen != nil || phase.now != .background { dress() }
    }

    private func dress() {
        guard let scene = windowScene else { return }
        if let chosen { scene.traitOverrides.userInterfaceStyle = chosen } else { scene.traitOverrides.remove(UITraitUserInterfaceStyle.self) }
    }
}

private struct AppRoot: View {
    let app: IOSAppDelegate
    let wear: (AppSettings.Theme) -> Void

    var body: some View {
        switch app.launch {
        case .ready(let services):
            SceneRoot(services: services, alerts: app.alerts).onChange(of: services.settings.theme, initial: true) { _, theme in wear(theme) }
        case .failed(let failure): UnreadableLibraryView(failure: failure) { app.relaunch() }.modifier(PaletteProvider())
        case .testHost: EmptyView()
        }
    }
}
#endif
