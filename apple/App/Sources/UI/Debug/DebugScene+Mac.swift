#if os(macOS) && DEBUG
import AppKit
import CueBridge
import CueStore
import SwiftUI

extension DebugScene {
    /// `projectform` 画面：项目表单经浮层弹出（同真用时，压暗的窗口上居中一块），给了 `-CuePadProject` 是编辑它（项目页垫在下面），否则新建。
    static func projectFormIfAsked(_ workspace: Workspace) async {
        guard scene == "projectform" else { return }
        await running("项目表单") {
            let asked = args.project == nil ? nil : workspace.currentProject
            let existing = if let asked { try await workspace.services.store.project(asked) } else { Project?.none }
            workspace.projectForm = .init(project: existing)
        }
    }

    static func seedDemo(_ services: AppServices) async {
        guard args.demo else { return }
        await seedRemote(services)
        await seedCue(services)
    }

    static func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }

    static func cueSample(after delay: Duration, services: AppServices) async {
        await Task.wait(for: delay)
        await running("Cue 说一句") {
            let message = try await services.store.addCueMessage(.cue, text: String(localized: "登录页修好了，要推送到 origin/main 吗？", table: "Demo"), urgent: true)
            guard let alerts = services.alerts else { return }
            let content = CueAlert.content(name: try await services.store.cueProfile()?.name, text: message.text)
            await alerts.post(message.id, title: content.title, body: content.body)
        }
    }

    /// 查一次就照 `-CuePadUpdate` 走到那一步；装不真装，只记一笔 update-installed。
    final class DemoUpdater: AppUpdater {
        weak var events: UpdaterEvents?
        var automatic = true
        static let version = AppVersion(
            short: "2026.11.25", build: "2611250930",
            notes: String(localized: "- 设置里的几组不再各套一张卡\n- 重启更新一次就到最新的一版", table: "Demo"))

        func check(early: Bool) {
            guard let events else { return }
            let version = Self.version
            events.checking()
            switch args.update ?? (scene == "settings" ? "latest" : "ready") {
            case "checking": break
            case "latest": events.latest(phased: false)
            // 同 Sparkle 报的（系统错误，按界面语言说）
            case "unreachable": events.failed(String(localized: "网络连接已中断。", table: "Demo"), installing: false)
            case "available": events.found(version)
            case "downloading": events.downloading(version, fraction: nil)
            case "installing": events.downloading(version, fraction: 0.43)
            case "preparing": events.preparing(version)
            case "failed":
                events.downloading(version, fraction: nil)
                events.failed(String(localized: "网络连接已中断。", table: "Demo"), installing: false)
            case "grow":
                events.downloading(version, fraction: nil)
                Task { @MainActor in
                    await Task.wait(for: .seconds(5))
                    events.preparing(version)
                    await Task.wait(for: .seconds(3))
                    events.ready(version)
                }
            default: events.ready(version)
            }
        }

        func install() {
            guard events?.relaunching(Self.version) == true else { return }
            print("update-installed")
            DebugHooks.mark("update-installed")
        }
    }

    /// 隔离实例里真跑 Cue 派活要有绑了文件夹的项目，而系统的选文件夹面板读写本机构建共用的偏好域（各检出同一个 bundle id），在后台也点不动。
    static func bindFolderIfAsked(_ store: CueStore) async {
        guard let path = args.folder else { return }
        let name = URL(filePath: path).lastPathComponent
        await running("绑文件夹的项目") {
            let existing = try await store.projects().first { $0.name == name }?.id
            let project = if let existing { existing } else { try await store.createProject(name: name, color: "#2F4A9E", icon: ProjectIcon.globe.rawValue).id }
            try await store.setDirectory(path, for: project)
        }
    }

    static func connectAgents(_ services: AppServices) async {
        await running("接入各家 Agent") {
            for kind in AgentKind.allCases where services.agents.integration.touches(kind) {
                try FileManager.default.createDirectory(at: services.agents.integration.home(of: kind), withIntermediateDirectories: true)
                await services.agents.detect(kind)
                services.connectAgents([kind])
            }
        }
    }

    static var mainWindow: NSWindow? { NSApp.windows.first { $0 is DebugWindow } }

    static func resizeWindow() {
        guard let size = windowSize, let window = mainWindow else { return }
        window.setContentSize(size)
        if offscreen { placeOffscreen(window) } else { window.center() }
    }

    static var offscreen: Bool { args.layoutOpts.offscreen }

    /// 放到所有屏幕的左下方之外。要在窗口第一次显示之前调用，否则会先在屏幕中央闪一下。
    static func placeOffscreen(_ window: NSWindow) {
        let screens = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        window.setFrameOrigin(NSPoint(x: screens.minX - window.frame.width - 1000, y: screens.minY - window.frame.height - 1000))
    }
}

/// Debug 构建的主窗口：`-CuePadOffscreen` 时不让系统把窗口夹回屏幕内（默认会留一截在屏幕边上）。
final class DebugWindow: MainShellWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        DebugScene.offscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// `menubar` 画面：截图只截普通层级的窗口，菜单栏面板拍不到，所以把它放在桌面图上拍（`cuebar` 是"对 Cue 说"的输入条）。
struct DebugMenuBarStage: View {
    var cueBar = false

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.79, green: 0.56, blue: 0.35), Color(red: 0.24, green: 0.33, blue: 0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            if cueBar { CueBarView(bar: nil).padding(.top, 120) } else { MenuBarPad().padding(.top, 40).padding(.bottom, 8) }
        }
    }
}
#endif
