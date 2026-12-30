import SwiftUI

struct Spinner: View {
    enum Size {
        case mini, small, regular
        var side: CGFloat {
            switch self {
            case .mini: 11
            case .small: 15
            case .regular: 20
            }
        }
    }

    var size = Size.small
    var ink: Color?
    /// 知道做到几成了就画到几成，不转
    var done: Double?
    @Environment(\.palette) private var palette

    init(_ size: Size = .small, on ink: Color? = nil, done: Double? = nil) { (self.size, self.ink, self.done) = (size, ink, done) }

    var body: some View {
        Group {
            if Motion.loops, done == nil {
                LoopLayer(kind: .orbit, color: ink ?? palette.ink2)
            } else {
                let width = size.side * 0.14
                Circle().stroke(palette.track, lineWidth: width)
                    .overlay { Circle().trim(from: 0, to: done ?? 0.3).rotation(.degrees(-90)).stroke(ink ?? palette.ink2, style: StrokeStyle(lineWidth: width, lineCap: .round)) }
                    .padding(width / 2)
                    .animation(Motion.fade, value: done)
            }
        }
        .frame(width: size.side, height: size.side)
        // 平台视图报的首行基线在它的上沿：和字按基线排时会整个掉到字下面
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
        .accessibilityElement()
        .accessibilityLabel("请稍候")
    }
}

struct OnTheWay: View {
    let size: CGFloat
    let color: Color
    var landed = false

    var body: some View {
        Group {
            if Motion.loops && !landed {
                LoopLayer(kind: .flight, color: color)
            } else {
                Image(.onTheWay).font(Glyph.at(size * 0.86)).foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
    }
}
