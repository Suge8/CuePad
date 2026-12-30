import SwiftUI

extension View {
    /// 跟着 `id` 做一件事，换了就从头做，认的总是最后那个。系统的 `task(id:)`、`onChange` 在同一帧里接连变几次时丢掉第三次起的，之后没人再叫它，就停在旧的上；
    /// 这里换一个就换一个视图起任务，留到上屏的那个一定起。
    func task(latest id: some Hashable, _ work: @escaping @MainActor () async -> Void) -> some View {
        background { Color.clear.task { await work() }.id(id) }
    }
}
