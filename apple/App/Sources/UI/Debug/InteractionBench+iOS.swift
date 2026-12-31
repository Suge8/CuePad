#if os(iOS) && DEBUG
import CueEditor
import CueStore
import Darwin
import QuartzCore
import UIKit

/// iOS 的 `-CuePadBench interact`（配 `-CuePadDemo YES`，iPhone 窄屏：底部三格、每格一摞，左边藏着侧栏）：单次交互那一下的主线程耗时，口径同 Mac 的 `InteractionBench`，
/// 每项一行 `INTERACT {json}` 写进隔离库目录下的 `interact.jsonl`（模拟器里的标准输出不好取），量完退出。
/// 动作是点击最终调用的同一条路（导航路径、会话条的 `openSession`、底栏换格的 `select`、浮窗与面板的状态），不经触摸投递。
/// 长按菜单与手势（滑动开合侧栏、右滑返回，以及看板上横滑的误触核对）由 `perf.py` 在模拟器上真按、真滑（`AWAIT` 行，`InteractionBench+iOSTouch`），
/// 从手指按下起量；每行的 `landed` 是量完时的根与推入的页。每项至少做两遍：第一遍是首次（要现建视图），之后是再次。
/// 演示库缺了要量的东西时写 `FAIL 原因` 并以 1 退出；全部量完写 `DONE`。`-CuePadInteractOnly 项,项` 只量列出的几项（同 Mac）。
/// - 冷启动·Cue 页：App 一打开就在 Cue 页上；`launchMs` 是进程启动到对话排出来（`PerfProbe` 的 `cue`）的墙钟毫秒，
///   主线程与帧从画面摆起来（`beginCold`）量到对话出来后一秒，指令数从进程启动算起。量真实大小的对话配 `CUEPAD_PERF_SEED`（`perf.py`）。
/// - 开设置、关设置：见 `SettingsBench`。
/// - 长文粘贴、长文打字：输入框（回复框、对 Cue 说）经剪贴板粘贴进一大段（诊断 JSON 那样，`pasted`），之后再敲一个字，
///   走键盘输入同一条路（`paste`、`UITextInput.insertText`），每个字一项；编辑页是正文已有那一大段时打字。`-CuePadPasteFile <路径>` 换成那个文件的内容。
/// - 打开长对话、长对话返回、上翻长对话、别处出字、流式出字：给了 `-CuePadSession <sessionID>` 才量那一条（配 `-CuePadLongChat YES -CuePadLongChatMessages <条数>`）。
///   打开与返回量 3 秒：长对话在忙的机器上 800ms 里画不完，那一圈没结束就不记账。
///   上翻先真拨一下离开最新处，再在进程里逐帧往上挪 40pt、挪 300 帧为一次，连着三次（越翻越早）；出字是像真的 Agent 那样追加三轮，量到写完，看主线程指令；别处出字是停在这一条、另一个会话（atlas）在出字。
/// - 点击回合：动作发出到主线程第一次回到空闲的主线程 CPU 毫秒（只取第一圈 ≥2ms 的 run loop）。
/// - 合计、最重一圈：动作后 800ms 里主线程 CPU 的总数与最重的一圈；指令数（百万条）是进程在这 800ms 里执行的，不随机器忙闲变。
/// - 掉帧：display link 相邻间隔超过 1.5 帧的次数。模拟器的合成与 GPU 和真机不同，只作参考。
/// - 内存：量完这一项时进程的 phys_footprint。
enum IOSInteractionBench {
    private static let turns = TurnLog()
    private static let coldFrames = FrameRecorder()

    static func beginCold() {
        coldFrames.start()
        turns.begin(CACurrentMediaTime(), root: nil)
    }

    private static func cold() async -> [String: Any] {
        if PerfProbe.firstSeen["cue"] == nil { await PerfProbe.wait(for: "cue") }
        await Task.wait(for: .seconds(1))
        var row = TurnLog.metrics(turns.finish(), instructions: 0, frames: coldFrames.stop())
        row["launchMs"] = ((PerfProbe.firstSeen["cue"] ?? .now).timeIntervalSince(PerfProbe.processStart) * 1000).rounded()
        row["name"] = "冷启动·Cue 页"
        row["footprintMB"] = footprintMB()
        return row
    }

    static func run(_ workspace: Workspace) async {
        await DebugScene.running("交互测量") { try await measureAll(workspace) }
    }

    private static func measureAll(_ workspace: Workspace) async throws {
        guard let dir = ProcessInfo.processInfo.environment["CUEPAD_LIBRARY_DIR"] else { return }
        let out = URL(filePath: dir).appending(path: "interact.jsonl")
        try Data().write(to: out)
        func write(_ line: String) {
            do {
                let handle = try FileHandle(forWritingTo: out)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data((line + "\n").utf8))
                try handle.close()
            } catch {
                DebugScene.abandon("交互测量的结果写不出", error)
            }
        }
        func fail(_ reason: String) -> Never {
            write("FAIL " + reason)
            exit(1)
        }
        let only = DebugScene.args.driveOpts.interactOnly.map { Set($0.split(separator: ",").map(String.init)) }
        func wants(_ name: String) -> Bool { only?.contains(name) ?? true }
        func row(_ row: [String: Any]) { write(jsonLine("INTERACT", row)) }
        func step(_ name: String, window: Duration = .milliseconds(800), finger: Finger? = nil, _ action: () -> Void = {}, until done: (() async -> Void)? = nil) async {
            guard wants(name) else { return }
            let pressed: (() async -> Void)? = finger.map { finger in { await Self.touch(write, name, finger) } }
            var measured = await measure(pressed: pressed, action, until: done ?? { await Task.wait(for: window) })
            measured["name"] = name
            measured["landed"] = Self.landed(workspace)
            measured["freezes"] = PerfProbe.freezes(workspace.services.diagnostics)
            row(measured)
        }
        let cold = await cold()
        if wants("冷启动·Cue 页") { row(cold) }
        await SettingsBench.run(workspace, only: only) { name, action in await step(name, action) }
        if let only, only.isSubset(of: SettingsBench.names.union(["冷启动·Cue 页"])) {
            write("DONE")
            exit(0)
        }
        await Task.wait(for: .seconds(3))
        let store = workspace.services.store
        let projects = (workspace.catalog?.projects ?? []).map(\.id)
        let sessions = try await store.sessionPage(SessionQuery(limit: 4)).items.map(\.state.id)
        let tasks = try await store.tasks(.inProgress, .todo).flatMap(\.tasks).filter { $0.parentID == nil }
        guard projects.count >= 2 else { fail("演示库里不到两个项目") }
        guard sessions.count >= 2 else { fail("演示库里不到两个会话") }
        guard let task = tasks.first(where: { $0.status == .todo && $0.piSessionID == nil }) else { fail("演示库里没有还没开始的任务") }
        guard let idea = try await store.cards(in: Project.defaultID).first else { fail("演示库的默认项目里没有灵感") }
        workspace.select(.shelf)
        await Task.wait(for: .seconds(1))
        for id in [projects[0], projects[0], projects[1]] {
            await step("书架点项目") { workspace.push(.project(id)) }
            await step("返回书架") { workspace.path.removeAll() }
        }
        guard let busiest = workspace.catalog?.openTasks.max(by: { $0.value < $1.value })?.key else { fail("演示库里没有带任务的项目") }
        workspace.push(.project(busiest))
        await Task.wait(for: .seconds(2))
        for _ in 0..<2 {
            await step("展开任务") { DebugScene.toggleTaskFold() }
            await step("收起任务") { DebugScene.toggleTaskFold() }
        }
        workspace.select(.cue)
        await Task.wait(for: .seconds(1))
        for _ in 0..<2 {
            await step("换到进展格") { workspace.turn(to: .progress) }
            await step("换回 Cue 格") { workspace.turn(to: .cue) }
        }
        for _ in 0..<2 {
            await step("Cue 翻回等你") { workspace.cue.turn(to: .hold) }
            await step("Cue 翻到对话") { workspace.cue.turn(to: .talk) }
        }
        for _ in 0..<2 {
            await step("开侧栏") { workspace.sidebarOpen = true }
            await step("收侧栏") { workspace.sidebarOpen = false }
        }
        for _ in 0..<2 {
            await step("展开 Cue 面板") { DebugScene.toggleCuePanel() }
            await step("收起 Cue 面板") { DebugScene.toggleCuePanel() }
        }
        if !callSteps.isDisjoint(with: only ?? callSteps) {
            await call(workspace, wants: wants) { name, window, action in await step(name, window: window, action) }
        }
        for id in [sessions[0], sessions[0], sessions[1]] {
            await step("会话条进会话") { workspace.openSession(id) }
            await step("会话返回 Cue") { workspace.path.removeAll() }
        }
        // 搜索页会话那一节列全后的列表滚动（`perf_interact.py` 带 `-CuePadSearchScope sessions` 起）：每帧 40pt 往下再往上
        if wants("会话列表滚动") {
            workspace.push(.search)
            await Task.wait(for: .seconds(1))
            guard let scroll = Self.scrollView(in: Self.window) else { fail("搜索页的会话那一段找不到可滚的列表") }
            for _ in 0..<2 { await stepScroll("会话列表滚动", scroll, step: { name, action in await step(name, action) }) }
        }
        if let chat = DebugScene.args.session {
            let id = SessionState.recordID(sessionID: chat)
            for _ in 0..<2 {
                await step("打开长对话", window: .seconds(3)) { workspace.openSession(id) }
                await step("长对话返回", window: .seconds(3)) { workspace.path.removeAll() }
            }
            if wants("上翻长对话"), let bounds = Self.window?.bounds {
                workspace.openSession(id)
                await Task.wait(for: .seconds(2))
                // 先真拨一下：贴着最新时进程里挪偏移会被跟随最新拉回去
                await Self.touch(write, "拨开长对话", .swipe(from: CGPoint(x: bounds.midX, y: bounds.midY - 100), to: CGPoint(x: bounds.midX, y: bounds.midY + 200)))
                await Task.wait(for: .seconds(3))
                guard let scroll = Self.scrollView(in: Self.window) else { fail("会话页上找不到对话的滚动区") }
                let driver = ScrollDriver(scroll, direction: -1)
                for _ in 0..<3 { await step("上翻长对话", until: { await driver.run(frames: 300) }) }
                workspace.path.removeAll()
                await Task.wait(for: .seconds(1))
            }
            if wants("别处出字") {
                workspace.openSession(id)
                await Task.wait(for: .seconds(2))
                await step("别处出字", until: { await DebugScene.stream("atlas", rounds: 3, store: store) })
                workspace.path.removeAll()
                await Task.wait(for: .seconds(1))
            }
            if wants("流式出字") {
                workspace.openSession(id)
                await Task.wait(for: .seconds(2))
                await step("流式出字", until: { await DebugScene.stream(chat, rounds: 3, store: store) })
                workspace.path.removeAll()
            }
        }
        workspace.select(.lane(.todo))
        await Task.wait(for: .seconds(1))
        for _ in 0..<2 {
            await step("进任务") { workspace.enter(task: task.id, grows: true) }
            await step("退出任务") { workspace.path.removeLast() }
        }
        if wants("任务成对话") {
            workspace.enter(task: task.id, grows: true)
            _ = try await store.requestLaunch(LaunchRequest(project: task.projectID, prompt: nil, token: "bench"), title: task.title, on: "demo-mac", card: task.id)
            await Task.wait(for: .seconds(1))
            let mac = DebugScene.demoRecorder(store)
            await step("任务成对话") { Task { await DebugScene.running("开会话") { try await mac.update(sessionID: "bench", state: .settled, projectID: task.projectID, launchToken: "bench") } } }
            workspace.path.removeAll()
            await Task.wait(for: .seconds(1))
        }
        await gestures(workspace, session: sessions[0], wants: wants, fail: fail) { name, window, finger, action in
            await step(name, window: window, finger: finger, action)
        }
        try await typeLong(workspace, session: sessions[0], card: idea.id, wants: wants, fail: fail, step: { name, action in await step(name, action) })
        // 最后量长按书架上的项目卡（放在最后：万一菜单没收起，不影响前面各项）：系统的长按菜单在进程内没有入口，由 perf.py 在模拟器上真按（`AWAIT 名 x y` 是要它按的点，屏幕坐标）。
        // 从手指按下起量 1.5 秒（菜单在按住约半秒后才弹出）；松手后菜单留着，请脚本点一下空白处收起
        workspace.select(.shelf)
        await Task.wait(for: .seconds(1))
        for _ in 0..<2 where wants("长按菜单") {
            guard let card = Self.longPressTarget(in: Self.window) else { fail("书架上找不到有长按菜单的项目卡") }
            await step("长按菜单", window: .milliseconds(1500), finger: .press(card))
            // 收起菜单不量（模拟器里点空白处、按 Esc 都收不起长按出来的菜单）：在进程里让菜单交互收起
            Self.dismissMenus()
            await Task.wait(for: .seconds(2))
        }
        write("DONE")
        exit(0)
    }

    private static var pasted: String {
        if let path = DebugScene.args.pasteFile {
            do {
                return try String(contentsOfFile: path, encoding: .utf8)
            } catch {
                DebugScene.abandon("粘贴文件读不了", error)
            }
        }
        func frame(_ depth: Int) -> [String: Any] {
            var node: [String: Any] = [
                "binaryUUID": "2B62913E-C889-35F4-98D9-FAC049B8284A", "offsetIntoBinaryTextSegment": 46132, "sampleCount": 1, "binaryName": "CuePad",
                "address": 4_378_998_836,
            ]
            if depth > 0 { node["subFrames"] = [frame(depth - 1)] }
            return node
        }
        let stacks = (0..<4).map { _ in ["threadAttributed": false, "callStackRootFrames": [frame(22)]] as [String: Any] }
        let tree = ["crashDiagnostics": [["callStackTree": ["callStacks": stacks]]]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
    }

    private static func typeLong(
        _ workspace: Workspace, session: UUID, card: UUID, wants: (String) -> Bool, fail: (String) -> Never,
        step: (String, () -> Void) async -> Void
    ) async throws {
        let text = pasted
        func type<View: UITextView>(_ field: String, into _: View.Type, pastes: Bool = true) async {
            await Task.wait(for: .seconds(2))
            guard let view = Self.first(View.self, in: Self.window) else { fail("\(field)：找不到输入框") }
            view.becomeFirstResponder()
            await Task.wait(for: .seconds(1.5))
            if pastes {
                UIPasteboard.general.string = text
                await step("长文粘贴·" + field) { view.paste(nil) }
            }
            view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
            for _ in 0..<5 { await step("长文打字·" + field) { view.insertText("a") } }
            view.resignFirstResponder()
            await Task.wait(for: .seconds(1))
        }
        if wants("长文打字·编辑页") {
            // 从它所在的项目页推入（同点开它的那条路）：直接从书架推入时 UIKit 的交互转场断言崩溃
            try await workspace.services.store.updateCard(card) { $0.body = text }
            workspace.select(.project(Project.defaultID))
            await Task.wait(for: .seconds(1.5))
            workspace.push(.card(card))
            await type("编辑页", into: CueTextView.self, pastes: false)
            workspace.path.removeAll()
        }
        if wants("长文打字·回复框") || wants("长文粘贴·回复框") {
            workspace.select(.cue)
            workspace.openSession(session)
            await type("回复框", into: GrowingTextView.self)
            workspace.services.settings.setReplyDraft(ComposerDraft(), for: session)
            workspace.path.removeAll()
        }
        if wants("长文打字·对 Cue 说") || wants("长文粘贴·对 Cue 说") {
            workspace.select(.cue)
            await type("对 Cue 说", into: GrowingTextView.self)
            workspace.cue.draft = ComposerDraft()
        }
    }

    private static func first<View: UIView>(_ type: View.Type, in view: UIView?) -> View? {
        guard let view, !view.isHidden else { return nil }
        if let found = view as? View, found.window != nil { return found }
        for sub in view.subviews { if let found = first(type, in: sub) { return found } }
        return nil
    }

    private static func stepScroll(_ name: String, _ scroll: UIScrollView, step: (String, () -> Void) async -> Void) async {
        let start = scroll.contentOffset
        let driver = ScrollDriver(scroll)
        await step(name) { driver.start() }
        driver.stop()
        scroll.setContentOffset(start, animated: false)
    }

    static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
    }

    private static func scrollView(in view: UIView?) -> UIScrollView? {
        guard let view else { return nil }
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height, !view.isHidden, view.window != nil,
           scroll.bounds.height > 300 { return scroll }
        for sub in view.subviews where !sub.isHidden && sub.alpha > 0 { if let found = scrollView(in: sub) { return found } }
        return nil
    }

    private static func measure(pressed: (() async -> Void)?, _ action: () -> Void, until done: () async -> Void) async -> [String: Any] {
        await viewTypesReady()
        await Task.wait(for: .milliseconds(1200))
        if let pressed { await pressed() }
        let recorder = FrameRecorder()
        recorder.start()
        let wall = Date().timeIntervalSince1970
        let instructions = instructionsMillions()
        turns.begin(CACurrentMediaTime(), root: Self.window?.layer)
        action()
        await done()
        var row = TurnLog.metrics(turns.finish(), instructions: instructions, frames: recorder.stop())
        row["at"] = wall
        row["footprintMB"] = footprintMB()
        return row
    }
}

private final class ScrollDriver: NSObject {
    private let scroll: UIScrollView
    private var link: CADisplayLink?
    private var direction: CGFloat
    private var left: (frames: Int, done: CheckedContinuation<Void, Never>)?

    init(_ scroll: UIScrollView, direction: CGFloat = 1) {
        self.scroll = scroll
        self.direction = direction
    }

    func run(frames: Int) async {
        await withCheckedContinuation { done in
            left = (frames, done)
            start()
        }
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate() }

    @objc private func tick() {
        let maxY = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        var y = scroll.contentOffset.y + 40 * direction
        if y >= maxY { y = maxY; direction = -1 } else if y <= -scroll.adjustedContentInset.top { direction = 1 }
        scroll.contentOffset.y = y
        guard let left else { return }
        if left.frames > 1 {
            self.left = (left.frames - 1, left.done)
        } else {
            self.left = nil
            stop()
            left.done.resume()
        }
    }
}
#endif
