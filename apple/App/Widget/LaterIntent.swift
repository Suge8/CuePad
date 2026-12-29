#if os(iOS)
import ActivityKit
import AppIntents
import CueStore
import SwiftUI

/// 展开的岛与锁屏上的「稍后」：正写着的那一件先放下。系统在 App 的进程里跑它，没开着就在后台起；小组件进程只拿它画那颗钮。
struct LaterIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("稍后")
    static let isDiscoverable = false
    /// App 起来时填上（`IOSAppDelegate.connect`）；资料库没打开就一直是失败，岛上照旧写着那一件
    @MainActor static var run: @MainActor (UUID) async throws -> Void = { _ in throw CancellationError() }

    @Parameter(title: "任务") var task: String

    init() {}

    init(_ task: UUID) { self.task = task.uuidString }

    func perform() async throws -> some IntentResult {
        guard let task = UUID(uuidString: task) else { throw CancellationError() }
        try await Self.run(task)
        return .result()
    }
}

struct LaterButton: View {
    let task: UUID
    let ink: Color
    let wash: Color

    var body: some View {
        Button(intent: LaterIntent(task)) {
            Text("稍后").font(IslandType.button).foregroundStyle(ink).padding(.horizontal, 14).frame(height: IslandType.buttonHeight).background(wash, in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

nonisolated extension CueNow {
    /// 放下这一件之后的样子：去掉它、件数少一、换下一件。下一件问了什么不在这一份里，先写它的名字，Mac 的新内容到了再换成问句
    func without(waiting task: UUID) -> CueNow {
        guard let index = items.firstIndex(where: { $0.waitingTask == task }) else { return self }
        var now = self
        if now.items.remove(at: index).kind == .asks { now.tally.asks -= 1 } else { now.tally.reply -= 1 }
        if index == 0 { now.first = nil }
        return now
    }
}
#endif
