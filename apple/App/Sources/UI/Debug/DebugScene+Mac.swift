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
            await alerts.post(title: content.title, body: content.body)
        }
    }

    /// 查一次就照 `-CuePadUpdate` 走到那一步（默认下好了一版）；装不真装，只记一笔 update-installed。
    final class DemoUpdater: AppUpdater {
        weak var events: UpdaterEvents?
        var automaticallyChecksForUpdates = true
        var checking: Bool { false }
        static let version = AppVersion(short: "2026.11.25", build: "2611250930")

        func checkInBackground() {
            let version = Self.version
            events?.checked(.found(version))
            if args.update == "confirm" { return events?.needsConfirm(version) ?? () }
            events?.downloading(version, preparing: false)
            switch args.update {
            case "downloading": return
            case "preparing": return events?.downloading(version, preparing: true) ?? ()
            // 同 Sparkle 报的（下载请求的系统错误，按界面语言说）
            case "failed": return events?.downloadFailed(version, String(localized: "网络连接已中断。", table: "Demo")) ?? ()
            case "grow":
                Task { @MainActor [weak self] in
                    await Task.wait(for: .seconds(5))
                    self?.events?.downloading(version, preparing: true)
                    await Task.wait(for: .seconds(3))
                    self?.finish()
                }
                return
            default: break
            }
            finish()
        }

        private func finish() {
            let version = Self.version
            events?.ready(version) { [weak self] in
                if self?.events?.relaunching(version, install: Self.installed) != true { Self.installed() }
            }
        }

        func showUpdate() {}

        private static func installed() {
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

    /// 布局反馈环的压力场景：数据持续变化（像首次启动导入）的同时，窗口宽度逐点扫过列数与目标栏的切换档位。
    /// 配合 `-AppleShowScrollBars Always`（滚动条占宽，内容高度一变可用宽度就变）最容易触发几何读数↔布局的循环；
    /// 出现循环时 SwiftUI 记 "Geometry action is cycling"，严重时 AppKit 因布局迭代超限抛异常退出。跑完自动退出。
    static func benchChurn(_ workspace: Workspace) async {
        await Task.wait(for: .seconds(1))
        guard let window = mainWindow else { return }
        let project = workspace.currentProject ?? Project.defaultID
        let widths = Array(stride(from: 900.0, through: 1500.0, by: 1))
        for (step, width) in widths.enumerated() {
            var frame = window.frame
            frame.size.width = width
            window.setFrame(frame, display: true)
            if step.isMultiple(of: 4) {
                workspace.attempt { _ = try await workspace.createCard(body: String(localized: "导入中 \(step)", table: "Demo") + "\n" + String(repeating: String(localized: "正文", table: "Demo"), count: step % 40), in: project) }
            }
            await Task.wait(for: .milliseconds(15))
        }
        NSApp.terminate(nil)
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

/// 检测器自检用的刻意布局环（`-CuePadGeometryLoop YES`）：读自己的宽度，窄了就变宽、宽了又变窄，
/// 正是"几何读数回写影响自身排版的状态"。`scripts/layout-stress.sh --inject-loop` 靠它证明压力场景抓得到这类环。
struct GeometryLoopProbe: View {
    @State private var wide = false

    var body: some View {
        Color.clear
            .frame(width: wide ? 40 : 20, height: 1)
            .onGeometryChange(for: Bool.self) { $0.size.width < 30 } action: { wide = $0 }
            .accessibilityHidden(true)
    }
}
#endif
