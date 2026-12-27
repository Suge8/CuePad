import SwiftUI

/// 跳到的那一条亮一下。亮的那一圈只在亮着、正淡出的几条上有：每条都备着一圈看不见的，长对话上翻时主线程多花百分之一二。
@Observable final class ChatHighlight {
    /// 亮着的是真，正淡出的是假
    private(set) var lights: [UUID: Bool] = [:]
    private var lit: Task<Void, Never>?

    func flash(_ id: UUID, for duration: Duration = .seconds(1.2)) {
        lit?.cancel()
        dim()
        lights[id] = true
        lit = Task { [weak self] in
            guard (try? await Task.sleep(for: duration)) != nil else { return }
            self?.dim()
        }
    }

    /// 淡完了才撤：跳过去时上面常有一段变高，淡到一半就撤的话系统不再给它排位置，会从那一条上脱开；连位置一起带动画也会。
    private func dim() {
        let fading = lights.filter(\.value).keys
        for id in fading { lights[id] = false }
        Task {
            try? await Task.sleep(for: .seconds(2 * Motion.Fade.duration))
            for id in fading where lights[id] == false { lights[id] = nil }
        }
    }
}

extension View {
    func lights(_ on: Bool) -> some View {
        animation(Motion.fade) { $0.opacity(on ? 1 : 0) }.transition(.asymmetric(insertion: .entry, removal: .identity))
    }
}
