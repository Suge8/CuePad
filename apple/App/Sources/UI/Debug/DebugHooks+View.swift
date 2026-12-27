import CueStore
import SwiftUI

extension View {
    /// 单次交互（`-CuePadBench interact`，仅 Mac）时记下这一行在窗口里的位置（左上为原点，`.global` 在 Mac 上就是窗口），只记看得见的那一页上的（`pageActive`；
    /// 藏起的页与预热的页还在视图树里、照样排版），离屏、页藏起时撤掉（`InteractionBench.rows`）：
    /// 前台量的"任务气泡开"用真实点击点任务行；宽屏跨阈值认中段读的那一条（看板卡、对话里的一条，`WidePage`）。平时什么都不挂。
    @ViewBuilder func benchSpot(_ id: some Hashable) -> some View {
        #if os(macOS) && DEBUG
        if InteractionBench.locatesRows { modifier(BenchSpot(id: id)) } else { self }
        #else
        self
        #endif
    }

    #if os(macOS)
    /// 调试预设（`-CuePadHover`，`DriveArgs.hoverPoints`）：这块盖住其中一点时画成指针停着的样子——后台截图里指针进不来；
    /// 给了 `hoverSeconds` 时停那么久后移开。按钮、行与卡、提示条的悬停都经它，平时什么都不挂。
    @ViewBuilder func presetHover(_ hovering: Binding<Bool>) -> some View {
        #if DEBUG
        let points = DebugHooks.args.driveOpts.hoverPoints
        if !points.isEmpty {
            onGeometryChange(for: Bool.self) { frame in points.contains { frame.frame(in: .global).contains($0) } } action: { hovering.wrappedValue = $0 }
                .task {
                    guard let seconds = DebugHooks.args.driveOpts.hoverSeconds, (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                    hovering.wrappedValue = false
                }
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// 同一个预设给要知道指针在哪一点的（`onContinuousHover`）：停在那儿时一直报这一点（自己的坐标），移开时报 nil。
    @ViewBuilder func presetPointer(_ moved: @escaping (CGPoint?) -> Void) -> some View {
        #if DEBUG
        let drive = DebugHooks.args.driveOpts
        if drive.hoverPoints.isEmpty { self } else { modifier(PresetPointer(points: drive.hoverPoints, seconds: drive.hoverSeconds, moved: moved)) }
        #else
        self
        #endif
    }
    #endif

    /// 验收时整个窗口按"减弱动态效果"、"降低透明度"、最大字号、增强对比度画（`-CuePadReduceMotion` 这几个）：不碰系统设置，Mac 上那是用户这台机器的全局设置。
    func debugAccessibility() -> some View {
        #if DEBUG
        let layout = DebugHooks.args.layoutOpts
        if layout.reduceMotion { ReduceMotion.shared.forced = true }
        // 环境也要改：系统自己的动效（符号动效、转场）读的是它
        return transformEnvironment(\._accessibilityReduceMotion) { if layout.reduceMotion { $0 = true } }
            .transformEnvironment(\._accessibilityReduceTransparency) { if layout.reduceTransparency { $0 = true } }
            .transformEnvironment(\.dynamicTypeSize) { if layout.largestType { $0 = .accessibility5 } }
            .transformEnvironment(\._colorSchemeContrast) { if layout.highContrast { $0 = .increased } }
        #else
        self
        #endif
    }

    func debugExposesCuePanel(_ toggle: @escaping () -> Void) -> some View {
        #if DEBUG
        onAppear { if DebugHooks.scripted { DebugScene.toggleCuePanel = toggle } }
        #else
        self
        #endif
    }

    #if os(iOS)
    func debugExposesModals(_ host: ModalHost) -> some View {
        #if DEBUG
        onAppear { DebugScene.modals = host }
        #else
        self
        #endif
    }
    #endif

    #if os(iOS)
    /// 会话页顶那一排的让开（`ChatFollow.showsHeader`）：`-CuePadHeaderHidden YES` 就绪前当作已滑去看历史（整排让开，拍截图）；
    /// `-CuePadHeaderCycle YES`（配录屏）就绪后来回走：滑去看历史（让开）→ 点顶上唤出 → 再滑（让开）→ 回到最新（回来），每步 1.5 秒。
    /// 走的是滚动区报读数与点顶部时调的同一些 `ChatFollow` 方法，滚动位置本身不动。
    func debugDrivesHeader(_ follow: Binding<ChatFollow>) -> some View {
        #if DEBUG
        onAppear {
            let away: @MainActor () -> Void = { follow.wrappedValue.scrolled(atNewest: false, nearOldest: false, byUser: true) }
            if DebugScene.args.layoutOpts.headerHidden { DebugScene.later(.seconds(1), away) }
            guard DebugScene.args.layoutOpts.headerCycle else { return }
            Task {
                await Task.wait(for: .seconds(3))
                let steps: [@MainActor () -> Void] = [away, { follow.wrappedValue.reveal() }, away, { follow.wrappedValue.jumpToNewest() }, away, { follow.wrappedValue.jumpToNewest() }]
                for step in steps {
                    step()
                    await Task.wait(for: .seconds(1.5))
                }
            }
        }
        #else
        self
        #endif
    }
    #endif

    /// `-CuePadTurnCycle YES`（配录屏）：就绪后把这一处的切页来回翻几遍（"更多"里的移到项目、任务气泡的子任务、搜索的范围），
    /// 第四下落在上一下的弹簧中途（中途反向）。`turn` 是界面上点那一下调的同一条路。
    func debugCyclesTurn(_ turn: @escaping @MainActor () -> Void) -> some View {
        #if DEBUG
        task {
            guard DebugScene.args.layoutOpts.turnCycle else { return }
            for pause in [3.0, 1.5, 1.5, 0.1, 1.5, 1.5] {
                guard await Task.wait(for: .seconds(pause)) else { return }
                turn()
            }
        }
        #else
        self
        #endif
    }

    /// `-CuePadLongTask YES`：挂在滚动区上，内容读到之后滚到一半。
    func debugScrollsToMiddle() -> some View {
        #if DEBUG
        modifier(MiddleScroll())
        #else
        self
        #endif
    }

    func debugExposesTaskFold(active: Bool = true, _ toggle: @escaping () -> Void) -> some View {
        #if DEBUG
        onChange(of: active, initial: true) { if active, DebugHooks.scripted { DebugScene.toggleTaskFold = toggle } }
        #else
        self
        #endif
    }

    /// 会话页直接打开 `-CuePadOpenPreview <标题或文件名>` 那张预览（对话里的预览到了再找）；`-CuePadQuotePreview <标题或文件名>` 是回复它（`Workspace.quote`）。
    func debugOpensPreview(in items: [ChatEntry], session: SessionState, _ opened: Binding<PreviewOpening?>, quote: @escaping (PreviewItem, UUID) -> Void) -> some View {
        #if DEBUG
        task(id: items.count) {
            let openings = items.flatMap { entry in entry.previews.map { PreviewOpening(preview: $0, batch: entry.previews, group: entry.id.uuidString) } }
            let quoting = DebugScene.args.quotePreview, opening = DebugScene.args.openPreview
            if let quoted = openings.first(where: { $0.preview.title == quoting || $0.preview.name == quoting }), let entry = quoted.entry { quote(quoted.preview, entry) }
            if let shown = openings.first(where: { $0.preview.title == opening || $0.preview.name == opening }) { opened.wrappedValue = shown }
        }
        #else
        self
        #endif
    }

    #if os(iOS)
    /// `-CuePadCompact <宽>`：按这么宽的窄窗口画（模拟器开不了分屏）；`-CuePadWindowSize <宽>x<高>` 同样按这么宽画、尺寸类不变（台前调度里拖小的宽屏窗口）。
    /// 不用场景的尺寸限制（`sizeRestrictions`）摆真窗口：模拟器是全屏应用模式，系统不理它（实测宽一直是整屏）。
    @ViewBuilder func debugCompact() -> some View {
        #if DEBUG
        let width = (DebugScene.args.layoutOpts.compact ?? 0)
        if width > 0 {
            environment(\.horizontalSizeClass, .compact).frame(width: width).frame(maxWidth: .infinity, alignment: .leading)
        } else if let size = DebugScene.windowSize {
            frame(width: size.width).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            self
        }
        #else
        self
        #endif
    }
    #endif

    /// 这一处正在过渡（如编辑页正在淡入）：截图的就绪标记等它停下。SwiftUI 自己驱动的动画在图层上看不出来，由视图自己报。
    func debugSettling(_ busy: Bool, fileID: String = #fileID, line: Int = #line) -> some View {
        #if DEBUG
        modifier(DebugSettling(busy: busy, place: "\(fileID):\(line)"))
        #else
        self
        #endif
    }

    func debugScrollsToOlder(_ proxy: ScrollViewProxy, ready: Bool) -> some View {
        #if DEBUG
        onChange(of: ready) { if ready { DebugScene.scrollIfNeeded(proxy) } }
        #else
        self
        #endif
    }

    #if os(macOS)
    /// 画面自己给了整窗的样子（`DebugScene.Entry.stage`）就换掉主窗口里的内容。
    @ViewBuilder func debugStage(_ workspace: Workspace) -> some View {
        #if DEBUG
        if let stage = DebugScene.entry?.stage { stage(workspace) } else { self }
        #else
        self
        #endif
    }

    func debugScene(_ workspace: Workspace) -> some View {
        #if DEBUG
        overlay { DebugScene.entry?.overlay?(workspace) }
        .task {
            guard await DebugScene.signalReady(workspace.services, { await DebugScene.prepare(workspace) }) else { return }
            for drive in DebugScene.drivers(workspace) { Task { await drive() } }
        }
        #else
        self
        #endif
    }
    #endif

    #if os(iOS)
    func debugScene(_ workspace: Workspace) -> some View {
        #if DEBUG
        overlay { DebugScene.entry?.overlay?(workspace) }
            .task {
                guard await DebugScene.signalReady(workspace.services, { await DebugScene.prepare(workspace) }) else { return }
                await withTaskGroup { group in
                    for drive in DebugScene.drivers(workspace) { group.addTask { await drive() } }
                }
            }
        #else
        self
        #endif
    }
    #endif
}

#if DEBUG
private struct DebugSettling: ViewModifier {
    let busy: Bool
    let place: String
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: busy, initial: true) { DebugScene.settling(id, busy ? place : nil) }
            .onDisappear { DebugScene.settling(id, nil) }
    }
}
#endif

#if os(macOS) && DEBUG
private struct BenchSpot<ID: Hashable>: ViewModifier {
    let id: ID
    @PageActive private var active
    @State private var last = Last()

    final class Last { var frame: CGRect? }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                last.frame = frame
                if active { InteractionBench.rows[id] = frame }
            }
            .onChange(of: active, initial: true) { InteractionBench.rows[id] = active ? last.frame : nil }
            .onDisappear { InteractionBench.rows[id] = nil }
    }
}
#endif

#if os(macOS) && DEBUG
private struct PresetPointer: ViewModifier {
    let points: [CGPoint]
    let seconds: Double?
    let moved: (CGPoint?) -> Void
    @State private var frame = CGRect.null

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .task {
                let end = seconds.map { Date.now.addingTimeInterval($0) } ?? .distantFuture
                while Date.now < end {
                    if let point = points.first(where: frame.contains) { moved(CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)) }
                    guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                }
                moved(nil)
            }
    }
}
#endif
