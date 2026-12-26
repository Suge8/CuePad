import CueStore
import SwiftUI

/// 第一次打开才现建的，启动时先建好：第一次建一种视图要现做它的类型信息与属性图，比再建一次贵好几倍
/// （iPhone 模拟器上进会话头一回 270 毫秒、换个会话再进 125 毫秒），这一下不压在第一次点开的那一帧上。
/// 什么时候建只这里定：开门那一幕开始后（`CueOpening`：它由 Core Animation 在进程外画，主线程忙着也不掉帧，门也不等这里）。
/// 先置 `Workspace.prewarmed`，各容器把藏着的页挂上、读好数据（手机另两格与侧栏、Mac 的进展页与 ⌘K 面板、Cue 页没露着的那一面），
/// 再在看不见的地方逐帧各建一遍会话页、新会话输入框、任务气泡、项目页（手机、iPad）、Cue 面板。三端同一份，挂在窗口的根上（`MainWindow`、`IOSRoot`）。
struct Prewarm: View {
    @Environment(Workspace.self) private var workspace
    @State private var step = Step.idle
    @State private var warmTask: TaskBubble.Request?

    private enum Step: CaseIterable {
        case idle, pages, session, newSession, taskBubble, project, cuePanel, done

        /// 要等数据读进来再排的那几样多等几帧
        var frames: Int { self == .taskBubble || self == .project ? 12 : 2 }
    }

    private static let size = CGSize(width: 900, height: 560)

    private static let session = SessionState(
        id: UUID(), sessionID: "prewarm", hostID: "", title: "", projectID: nil, state: .known(.ended), detail: nil, folder: nil,
        lastPrompt: nil, lastReply: nil, question: nil, notify: nil, stateSince: .distantPast, busySince: nil, createdAt: .distantPast,
        modifiedAt: .distantPast)

    /// 带着现成的一份（`seed`）：页不去读库；不在前台，不记已读（`SessionPage.seeing`）
    private static var route: SessionRoute {
        SessionRoute(id: session.id, sessionID: session.sessionID, seed: Snapshot(unread: SessionDigest(session: session, project: nil, deliveries: [], messages: messages)))
    }

    private static let messages = [
        ChatMessage(sessionID: "prewarm", entryID: "1", seq: 1, role: .user, text: "把这个函数改成异步的", at: .distantPast),
        ChatMessage(
            sessionID: "prewarm", entryID: "2", seq: 2, role: .pi,
            text: "改好了：\n\n- 调用方都加了 `await`\n- 错误经 `throws` 抛出\n\n```swift\nfunc load() async throws {}\n```\n\n| 文件 | 改动 |\n| --- | --- |\n| a.swift | +3 −1 |", at: .distantPast),
    ]

    var body: some View {
        ZStack {
            switch step {
            case .session: SessionPage(Self.route)
            case .newSession: NewSessionInput(start: SessionStart())
            case .taskBubble:
                if let warmTask {
                    BubbleFrame(placement: BubblePlacement(source: .unanchored, container: CGRect(origin: .zero, size: Self.size), insets: EdgeInsets())) {
                        TaskBubble(request: warmTask)
                    } area: {
                        EmptyView()
                    }
                }
            case .project:
                // 任务最多的那个项目：任务行、卡墙各样都建到
                #if os(iOS)
                if let id = workspace.catalog?.openTasks.max(by: { $0.value < $1.value })?.key ?? workspace.catalog?.projects.first?.id {
                    ProjectScreen(projectID: id).environment(\.pagePrefetch, true)
                }
                #endif
            case .cuePanel: CueNowPanel(brain: nil) {}
            default: Color.clear
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .opacity(0)
        .allowsHitTesting(false)
        .readerHidden(true)
        .pageActive(step == .taskBubble)
        .task(id: workspace.isLibraryReady && CueOpening.shared.phase != .shut) {
            guard workspace.isLibraryReady, CueOpening.shared.phase != .shut, !workspace.prewarmed else { return }
            let tasks = try? await workspace.services.store.tasks(.inProgress, .todo)
            if let task = tasks?.lazy.flatMap(\.tasks).first(where: { $0.parentID == nil }) {
                warmTask = TaskBubble.Request(task: task.id, step: nil, source: .unanchored)
            }
            await NextFrame.wait()
            await NextFrame.wait()
            for next in Step.allCases.dropFirst() {
                step = next
                if next == .pages {
                    workspace.prewarmed = true
                    #if os(macOS)
                    workspace.pages.premount(.progress)
                    #endif
                }
                for _ in 0..<next.frames { await NextFrame.wait() }
            }
        }
    }
}
