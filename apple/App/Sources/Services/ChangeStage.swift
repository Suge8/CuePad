import CueStore
import Foundation
import Observation
import QuartzCore

/// 变化的光、声、触感在这里开演：读到的变化（`play`）与你亲手按下的那一下（`press`）都照轻重表（`StateMark`）来。
/// 画光的各处（`changeLight`）只看自己那件事此刻有没有光。
@Observable
final class ChangeStage {
    struct Light: Equatable {
        let id: Int
        let kind: StateChange.Kind
        let look: StateMark.Light
        /// 光真的画出来时手机震哪一下：别处完成的那件不在眼前就不震（`lit`）
        let feel: StateMark.Feel?
        /// 图层时钟上的起点（`CACurrentMediaTime`）：卡换了地方，新的那一处从同一刻接着画
        let start: CFTimeInterval
    }

    struct Felt: Equatable {
        let id: Int
        let feel: StateMark.Feel
    }

    private(set) var lights: [UUID: Light] = [:]
    private(set) var felt: Felt?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var pressedAt = -CFTimeInterval.infinity
    @ObservationIgnored private var landing: Task<Void, Never>?

    /// 一趟连同落定的那一下多久放完
    static let lasts: TimeInterval = 1.15
    static let lands: TimeInterval = 0.5
    /// 几件一起变时最多几张走光、前后差多少；其余直接到位
    private static let most = 3
    private static let gap: TimeInterval = 0.09
    /// 隔不到这么久的几个变化算一起到的
    static let together: TimeInterval = 0.4
    /// 隔这么近又按一件算连着点：光减半
    private static let streak: TimeInterval = 1.2

    init(settings: AppSettings) { self.settings = settings }

    func play(_ changes: [StateChange]) {
        // 一批变化常分几次提交连着到
        let now = CACurrentMediaTime(), playing = lights.values.count { $0.start > now - Self.together }
        let fresh = changes.filter { lights[$0.work]?.kind != $0.kind && $0.kind.mark.light != nil }
        for (index, change) in fresh.prefix(max(0, Self.most - playing)).enumerated() {
            let mark = change.kind.mark
            light(change.work, change.kind, mark.light!, feel: change.kind == .done ? mark.feel : nil, after: Double(playing + index) * Self.gap)
        }
    }

    /// 你按下的那一下：不等写库。写成了 `land`，没成 `drop`。
    func press(_ work: UUID, _ kind: StateChange.Kind) {
        let mark = kind.pressed, now = CACurrentMediaTime()
        if var look = mark.light {
            if now - pressedAt < Self.streak { look.strength /= 2 }
            light(work, kind, look, after: 0)
        }
        pressedAt = now
        if let sound = mark.sound { settings.play(sound) }
        if let feel = mark.feel { self.feel(feel) }
        landing?.cancel()
    }

    /// 写成了：卡落定时（按下起 `lands` 秒）给最后一下，那时已经不是这样了（马上撤销）就不给。连着点几件只给最后那件的
    func land(_ kind: StateChange.Kind, if holds: @escaping () async -> Bool) {
        guard let last = kind.pressed.landing else { return }
        landing?.cancel()
        landing = Task { [weak self, at = pressedAt + Self.lands] in
            guard (try? await Task.sleep(for: .seconds(max(at - CACurrentMediaTime(), 0)), tolerance: .zero)) != nil, await holds(), !Task.isCancelled, let self else { return }
            settings.play(last.sound)
            self.feel(last.feel)
        }
    }

    func drop(_ work: UUID) { lights[work] = nil }

    /// 有一处把这道光画出来了。几处同时画的，只算头一处。
    func lit(_ light: Light) {
        guard let (work, playing) = lights.first(where: { $0.value.id == light.id }), let feel = playing.feel else { return }
        lights[work] = Light(id: light.id, kind: light.kind, look: light.look, feel: nil, start: light.start)
        self.feel(feel)
    }

    func feel(_ feel: StateMark.Feel) {
        count += 1
        felt = Felt(id: count, feel: feel)
    }

    private func light(_ work: UUID, _ kind: StateChange.Kind, _ look: StateMark.Light, feel: StateMark.Feel? = nil, after delay: TimeInterval) {
        count += 1
        let light = Light(id: count, kind: kind, look: look, feel: feel, start: CACurrentMediaTime() + delay)
        lights[work] = light
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay + Self.lasts))
            if self?.lights[work]?.id == light.id { self?.lights[work] = nil }
        }
    }
}
