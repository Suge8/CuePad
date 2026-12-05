import SwiftUI

struct CueAvatar: View {
    nonisolated enum Size {
        case inline, row, header, card, hero, heroLarge

        /// 第二、三档动作（偶发的小动作、对事的反应）在这么大时才看得清；会话条行里、底栏那几个只留常驻待机
        var lively: Bool { side >= Size.header.side }

        var side: CGFloat {
            switch self {
            case .inline: 16
            case .row: 32
            case .header: 48
            case .card: 64
            case .hero: 92
            case .heroLarge: 112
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
                face.padding(side * 0.06).frame(width: side, height: side).compositingGroup().cueMarks(size: side, beat: beat)
                    .background(plate ? palette.hair : .clear, in: .circle)
            }
        }
        .readerHidden(true)
    }

    /// 拆层的那只（`CueRig`）：换拍连续地走，停着时待机（`LoopsPlay` 为假时不待机）。贴图还没解好时画静止图，与停稳的样子逐像素相同。
    @ViewBuilder private var face: some View {
        if let sheet = CueSheet.shared.image {
            CueRigView(beat: beat, sheet: sheet, idle: loops, reduced: reduceMotion, lively: size.lively, stir: size.lively ? cue?.stir : nil)
        } else {
            Image(beat.still).resizable().scaledToFit()
        }
    }

    private var inline: some View {
        Image(beat.still).resizable().scaledToFit()
            .frame(width: size.side * 1.45).offset(y: size.side * 0.08)
            .frame(width: size.side, height: size.side, alignment: .top)
            .background(plate ? palette.paper : .clear)
            .clipShape(.circle)
            .cueMarks(size: size.side, beat: beat)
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
