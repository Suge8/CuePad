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
                let ink = LinearGradient(colors: [ramp[2], ramp[3], ramp[2]], startPoint: .topLeading, endPoint: .bottomTrailing), pen = StrokeStyle(lineWidth: Self.line, lineCap: .round)
                ZStack {
                    line.stroke(ink, style: StrokeStyle(lineWidth: 3 * Self.line)).blur(radius: 5).opacity(0.6)
                    line.stroke(ink, style: pen)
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
