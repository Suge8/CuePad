import CueStore
import SwiftUI

/// 变化的那道光画在哪（`ChangeStage`）：卡、行、会话页各挂一句，说清自己是哪件事；没有光时什么都不挂。
/// 减弱动态效果时光不走：整张亮一下、淡掉。
extension View {
    func changeLight(_ work: UUID?, radius: CGFloat) -> some View {
        overlay { ChangeLightSpot(work: work) { light, tint in
            if Motion.reduced {
                SweepLayer(sweep: .glow, color: tint, strength: light.look.strength, start: light.start, radius: radius)
            } else {
                Tide(light: light, radius: radius)
            }
        } }
    }

    /// 完成的那件落定时，行首的状态记号散开一圈。
    func changeRing(_ work: UUID?) -> some View {
        overlay { ChangeLightSpot(work: work) { light, tint in
            if light.kind == .done, !Motion.reduced {
                SweepLayer(sweep: .ring, color: tint, strength: light.look.strength, start: light.start + ChangeStage.lands)
                    .frame(width: 52, height: 52)
            }
        } }
    }

    /// 正开着的会话完成了：一道潮从纸底走过，在回复框背后。
    func changeSwell(_ work: UUID?) -> some View {
        overlay(alignment: .bottom) { ChangeLightSpot(work: work) { light, tint in
            if light.kind == .done {
                SweepLayer(sweep: Motion.reduced ? .glow : .swell, color: tint, strength: light.look.strength, start: light.start)
                    .frame(height: Motion.reduced ? 2 * DotField.cell : 220)
            }
        } }
    }
}

private struct Tide: View {
    let light: ChangeStage.Light
    let radius: CGFloat
    @Environment(\.palette) private var palette

    var body: some View { GrainTide(ramp: GrainLight.Ramp(light.look.tone.grain, palette), look: light.look, start: light.start, radius: radius) }
}

private struct ChangeLightSpot<Light: View>: View {
    let work: UUID?
    @ViewBuilder let draw: (ChangeStage.Light, Color) -> Light
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @PageActive private var active

    var body: some View {
        if let work, active, let light = services.stage.lights[work] {
            draw(light, light.look.tone.tint(palette)).id(light.id)
                .allowsHitTesting(false).readerHidden(true)
                .onAppear { services.stage.lit(light) }
        }
    }
}

extension StateMark.Light.Tone {
    fileprivate var grain: CueNow.Tone {
        switch self {
        case .reply: .reply
        case .asks: .asks
        case .working: .moving
        }
    }

    fileprivate func tint(_ palette: Palette) -> Color {
        switch self {
        case .reply: palette.signal(.reply).fill
        case .asks: palette.signal(.asks).fill
        case .working: palette.signature
        }
    }
}

/// 标题旁那句「已完成」：看着的时候完成的，对勾写一笔出来；打开时早已完成的直接写着。
struct DoneNote: View {
    @State private var drawn: CGFloat = 1
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    let work: UUID

    private static let side: CGFloat = 12

    var body: some View {
        HStack(spacing: Spacing.tight) {
            CheckStroke().trim(from: 0, to: drawn)
                .stroke(style: StrokeStyle(lineWidth: Self.side / 10, lineCap: .round, lineJoin: .round))
                .frame(width: Self.side, height: Self.side).readerHidden(true)
            Text("已完成")
        }
        .foregroundStyle(palette.replied)
        .onAppear {
            guard services.stage.lights[work]?.kind == .done, !Motion.reduced else { return }
            drawn = 0
            withAnimation(Motion.Write.stroke) { drawn = 1 }
        }
    }
}

nonisolated private struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addLines([(-8, 0), (-3, 5), (8, -7)].map { CGPoint(x: rect.midX + $0 / 24 * rect.width, y: rect.midY + $1 / 24 * rect.height) })
        }
    }
}

#if os(iOS)
/// 状态变化的触感，全 App 只在窗口的根上挂这一处；震哪一下由轻重表定（`StateMark`）。
struct ChangeFeel: ViewModifier {
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content.sensoryFeedback(trigger: services.stage.felt) { _, felt in
            switch felt?.feel {
            case .press: .impact(weight: .heavy)
            case .land: .impact(weight: .light)
            case .soft: .impact(flexibility: .soft, intensity: 0.6)
            case .warning: .warning
            case .error: .error
            case nil: nil
            }
        }
    }
}
#endif
