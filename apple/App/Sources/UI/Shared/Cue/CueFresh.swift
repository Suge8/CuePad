import SwiftUI

extension EnvironmentValues {
    /// 这一条还没看过：气泡沿边走一圈细绿（`FreshRim`），看过了淡掉
    @Entry var cueFresh = false
}

struct FreshRim<Outline: InsettableShape>: View {
    let outline: Outline
    @Environment(\.cueFresh) private var fresh
    @Environment(\.palette) private var palette
    /// 走到几成；没标过的不挂这一层
    @State private var drawn: Double?

    private static var line: CGFloat { 1.5 }

    var body: some View {
        ZStack {
            if let drawn {
                let ramp = palette.grain(.reply), line = outline.inset(by: Self.line / 2).trim(from: 0, to: drawn)
                let ink = LinearGradient(colors: [ramp[2], ramp[3], ramp[2]], startPoint: .topLeading, endPoint: .bottomTrailing)
                // 线当遮罩，渐变在底下。直接拿渐变去描的话，线每走一步、气泡每长一点，系统都在主线程上把整颗气泡那么大的一张图重画一遍（iOS、macOS 27 实测）
                ZStack {
                    ink.padding(-Self.line).mask { line.stroke(style: StrokeStyle(lineWidth: 3 * Self.line)) }.blur(radius: 5).opacity(0.6)
                    ink.mask { line.stroke(style: StrokeStyle(lineWidth: Self.line, lineCap: .round)) }
                }
                .opacity(fresh ? 1 : 0)
                .animation(Motion.Rim.fade, value: fresh)
                .onAppear { withAnimation(Motion.reduced ? nil : Motion.Rim.draw) { self.drawn = 1 } }
            }
        }
        .onChange(of: fresh, initial: true) { if fresh, drawn == nil { drawn = 0 } }
        .allowsHitTesting(false)
        .accessibilityLabel("新消息")
        .readerHidden(!fresh)
    }
}
