import SwiftUI

extension View {
    /// 跟着 `id` 做一件事，换了就从头做，认的总是最后那个，换回原来那个也算。系统的 `task(id:)`、`onChange` 在同一帧里接连变几次时丢掉第三次起的，之后没人再叫它，
    /// 就停在旧的上；这里换一次就换一个视图起任务，留到上屏的那个一定起。
    func task(latest id: some Hashable, _ work: @escaping @MainActor () async -> Void) -> some View { modifier(LatestTask(id: id, work: work)) }
}

/// 视图按第几次认，不按 `id`：换的那一下带着动画，旧视图要淡完才撤，这时换回原来那个，SwiftUI 把旧视图请回来、不算又上了一次屏，没人替它起任务，就停在中间那个上。
private struct LatestTask: ViewModifier {
    let id: AnyHashable
    let work: @MainActor () async -> Void
    @State private var turns = LatestTurns()

    func body(content: Content) -> some View {
        let turn = turns.turn(for: id)
        content
            .background { Color.clear.onAppear { turns.start(turn, work) }.id(turn) }
            .onDisappear { turns.stop() }
    }
}

/// 第几次只在这里数，是不是最后那次也只问它。
private final class LatestTurns {
    private var id: AnyHashable?
    private var last = 0
    private var task: Task<Void, Never>?

    func turn(for id: AnyHashable) -> Int {
        if self.id != id { (self.id, last) = (id, last + 1) }
        return last
    }

    func start(_ turn: Int, _ work: @escaping @MainActor () async -> Void) {
        guard turn == last else { return }
        // 前一次由后一次亲手取消，不等它的视图撤走
        stop()
        task = Task { await work() }
    }

    func stop() { task?.cancel() }
}
