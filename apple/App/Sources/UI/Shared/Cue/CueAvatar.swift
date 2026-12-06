import SwiftUI

struct CueAvatar: View {
    nonisolated enum Size {
        case inline, row, header, card, hero, heroLarge, stage

        /// 对事的反应（发出一句、欸？、打字）在这么大时才看得清；会话条行里、底栏那几个只留常驻待机
        var lively: Bool { side >= Size.header.side }

        var side: CGFloat {
            switch self {
            case .inline: 16
            case .row: 32
            case .header: 48
            case .card: 64
            case .hero: 92
            case .heroLarge: 112
            case .stage: 200
            }
        }
    }

    let beat: CueBeat
    let size: Size
    let plate: Bool
    /// 这只是不是那个 Cue 本人（不是设置里的示意）：是的话对它的事反应（`CueMoments`）
    let cue: CueWatch?
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cueHeld) private var held
    @LoopsPlay private var loops

    init(_ beat: CueBeat, size: Size, plate: Bool = true, cue: CueWatch? = nil) {
        (self.beat, self.size, self.plate, self.cue) = (beat, size, plate, cue)
    }

    var body: some View {
        let side = size.side
        Group {
            if size == .inline {
                inline
            } else {
                face.frame(width: side, height: side)
                    .background(plate ? palette.hair : .clear, in: .circle)
            }
        }
        .readerHidden(true)
    }

    /// 会动的那只（`CueLineRigView`）：停着时待机（`LoopsPlay` 为假时不待机）；减弱动态效果时画静止的样子
    @ViewBuilder private var face: some View {
        if reduceMotion {
            CueLineFace(held ?? beat)
        } else {
            CueLineRigView(beat: held ?? beat, idle: loops, stir: size.lively ? cue?.stir : nil)
        }
    }

    /// 文字里那只最小的（16pt）：底是纸色的圆，取景只框到头（`CueLine.Tier`）
    private var inline: some View {
        face.frame(width: size.side, height: size.side)
            .background(plate ? palette.paper : .clear, in: .circle)
    }
}

struct CueMark: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let name = workspace.cue.name
        CueAvatar(.resting, size: .inline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name) 说")
            #if os(macOS)
            .help(name)
            #endif
    }
}

extension EnvironmentValues {
    /// 开门时 Cue 要落的那只头像藏着，先画落地那张图的这一拍（`CueOpening.Phase.held`）
    @Entry var cueHeld: CueBeat?
}
