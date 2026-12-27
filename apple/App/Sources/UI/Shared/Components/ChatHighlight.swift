import SwiftUI

/// 跳到的那一条亮一下。亮的那一圈只在刚跳过的几条上有：每条都备着一圈看不见的，长对话上翻时主线程多花百分之一二。
@Observable final class ChatHighlight {
    /// 亮着的是真，淡出了的是假
    private(set) var lights: [UUID: Bool] = [:]
    private var course: Task<Void, any Error>?

    /// 亮、淡、撤是一条时间线，又跳一次就从头走，撤的时候各条都早已淡完。跳过去时上面常有一段变高，淡到一半就撤的话系统不再给那一圈排位置，会从那一条上脱开；连位置一起带动画也会。
    func flash(_ id: UUID, for duration: Duration = .seconds(1.2)) {
        lights = lights.mapValues { _ in false }
        lights[id] = true
        course?.cancel()
        course = Task {
            // 睡醒了、还在排队等主线程时又跳了一次：取消拦不住已经醒来的，接着走之前自己看一眼
            try await Task.sleep(for: duration)
            try Task.checkCancellation()
            lights[id] = false
            try await Task.sleep(for: .seconds(2 * Motion.Fade.duration))
            try Task.checkCancellation()
            lights = [:]
        }
    }
}

extension View {
    func lights(_ on: Bool) -> some View {
        animation(Motion.fade) { $0.opacity(on ? 1 : 0) }.transition(.asymmetric(insertion: .entry, removal: .identity))
    }
}
