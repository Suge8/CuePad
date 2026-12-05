import QuartzCore

/// 偶发小动作的钟：全 App 一个，按 `CACurrentMediaTime` 分格（`Fidget.every`），每格一刻（`Fidget.moment`）把格号交给在听的每一只。
/// 同屏几只同一拍的头像在同一刻取到同一个动作；没有头像在听（都不在 `stirring`）时不计时，在听时一格醒一次。
final class CueFidgetClock {
    static let shared = CueFidgetClock()
    private let rigs = NSHashTable<CueRig>.weakObjects()
    private var ticking: Task<Void, Never>?

    func join(_ rig: CueRig) {
        rigs.add(rig)
        if ticking == nil { ticking = Task { [weak self] in await self?.tick() } }
    }

    func leave(_ rig: CueRig) {
        rigs.remove(rig)
        guard rigs.allObjects.isEmpty else { return }
        ticking?.cancel()
        ticking = nil
    }

    private func tick() async {
        while !rigs.allObjects.isEmpty {
            let now = CACurrentMediaTime()
            var slot = Int((now / CueRig.Fidget.every).rounded(.down))
            if CueRig.Fidget.moment(slot) <= now { slot += 1 }
            let at = CueRig.Fidget.moment(slot)
            guard (try? await Task.sleep(for: .seconds(at - now), tolerance: .milliseconds(50))) != nil else { return }
            for rig in rigs.allObjects { rig.fidget(slot, at: at) }
        }
        ticking = nil
    }
}
