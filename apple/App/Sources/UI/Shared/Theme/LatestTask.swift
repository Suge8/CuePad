import SwiftUI

extension View {
    /// 跟着 `id` 做一件事，换了就从头做，认的总是最后那个。系统的 `task(id:)`、`onChange` 在同一帧里接连变几次时丢掉第三次起的，之后没人再叫它，就停在旧的上；
    /// 这里换一个就换一个视图起任务，留到上屏的那个一定起。
    func task(latest id: some Hashable, _ work: @escaping @MainActor () async -> Void) -> some View { modifier(LatestTask(id: id, work: work)) }
}

/// 上一个由后来的那个亲手取消，不靠它的视图撤走：换的那一下带着动画时，旧视图要留到淡完才撤，它做的那件反而后做完、把新的盖回旧的。
private struct LatestTask<ID: Hashable>: ViewModifier {
    let id: ID
    let work: @MainActor () async -> Void
    @State private var running = Running()

    final class Running { var task: Task<Void, Never>? }

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.onAppear {
                    running.task?.cancel()
                    running.task = Task { await work() }
                }.id(id)
            }
            .onDisappear { running.task?.cancel() }
    }
}
