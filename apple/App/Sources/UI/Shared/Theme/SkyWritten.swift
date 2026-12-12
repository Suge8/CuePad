import SwiftUI

extension View {
    /// 写在天上（Cue 页里不是气泡的那几样：时间、动静、经过、你那句底下的状态、在跑的那一行）：不垫卡片、不套胶囊。
    /// 字按这一段天换墨（`Palette.skyInk`：暗的天上是浅字与亮的状态色，清晨是深字），带一格硬影；字底下那一小片天按网点往同一个色上靠
    /// （同天空一张抖动表），四周散开：压到云上也读得出，在本来就暗的天上几乎看不出它。
    /// 否决过：玻璃卡片与胶囊（同气泡分不开，一屏全是卡）；一片往右散的雾（仍是一块底）；白色网点的云（像素对话框，还是卡）。
    /// 里面的颜色要在这之内取（子视图自己读环境，或用 `OnSky` 拿配色）：调用处手里的 `palette` 是换墨之前那一层的。
    func onSky() -> some View { modifier(SkyWritten()) }

    /// 写在天上的一行：压深的那片跟着各行自己的长短走，不是一个框。一行都没报的，整块算一行。
    func skyRow() -> some View { anchorPreference(key: SkyRows.self, value: .bounds) { [$0] } }
}

/// 写在天上的一块，配色照天上的那一套给进来：调用处的几行字是就地拼的、没有自己的视图去读环境时用它。
struct OnSky<Content: View>: View {
    @ViewBuilder let content: (Palette) -> Content

    var body: some View { Inked(content: content).onSky() }

    private struct Inked: View {
        let content: (Palette) -> Content
        @Environment(\.palette) private var palette

        var body: some View { content(palette) }
    }
}

private struct SkyRows: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) { value += nextValue() }
}

private struct SkyWritten: ViewModifier {
    @Environment(\.palette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let ink = palette.skyInk(CueSky.period(dark: palette.dark)), shade = ink.shade
        content
            .environment(\.colorScheme, ink.scheme)
            // 硬影只给浅字：深字描一圈白是糊的
            .shadow(color: ink.scheme == .dark ? shade : .clear, radius: 0, x: 1, y: 1)
            .padding(.vertical, Spacing.tight).padding(.horizontal, Spacing.item)
            .backgroundPreferenceValue(SkyRows.self) { rows in
                GeometryReader { room in
                    SkyShade(rows: rows.isEmpty ? [CGRect(origin: .zero, size: room.size)] : rows.map { room[$0] }, color: shade, solid: contrast == .increased)
                }
            }
    }
}

/// 各行字底下那片换了色的天：行里最密，往四周按网点散开；上下沿随一条缓的起伏错开，右边跟着各行的长短。画在比自己大一圈（`reach`）的画布上。
private struct SkyShade: View {
    let rows: [CGRect]
    let color: Color
    /// 增强对比度：行里铺实。
    let solid: Bool
    @Environment(\.displayScale) private var scale

    private static let reach: CGFloat = 44
    private static let density = 0.8

    var body: some View {
        Canvas { [rows, color, most = solid ? 1 : Self.density, cell = Halftone.cell(scale: scale)] context, size in
            let columns = Int((size.width / cell).rounded(.up)), lines = Int((size.height / cell).rounded(.up))
            var dense = [Double](repeating: 0, count: columns * lines)
            for row in rows {
                // 开合中途有的行排在这一块之外（被裁着）：只画落在画布里的那一截
                let reached = row.insetBy(dx: -Self.reach, dy: -Self.reach).offsetBy(dx: Self.reach, dy: Self.reach).intersection(CGRect(origin: .zero, size: size))
                guard !reached.isEmpty else { continue }
                for y in Int(reached.minY / cell)..<min(lines, Int((reached.maxY / cell).rounded(.up))) {
                    for x in Int(reached.minX / cell)..<min(columns, Int((reached.maxX / cell).rounded(.up))) {
                        let at = CGPoint(x: (CGFloat(x) + 0.5) * cell - Self.reach, y: (CGFloat(y) + 0.5) * cell - Self.reach)
                        dense[y * columns + x] = max(dense[y * columns + x], Self.cover(at, of: row))
                    }
                }
            }
            var path = Path()
            for y in 0..<lines {
                for x in 0..<columns where dense[y * columns + x] * most > Halftone.bayer(x, y) {
                    path.addRect(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell))
                }
            }
            context.fill(path, with: .color(color))
        }
        .padding(-Self.reach)
        .allowsHitTesting(false)
    }

    /// 这一点离这一行多近（0…1）：四边各有一段渐近，右边拖得最长；上下沿的起点随横向起伏。
    private static func cover(_ at: CGPoint, of row: CGRect) -> Double {
        ease(at.x - (row.minX - 14), over: 32) * ease(row.maxX + 18 - at.x, over: 60)
            * ease(at.y - (row.minY - 8 - 8 * lump(at.x / 34)), over: 22) * ease(row.maxY + 8 + 8 * lump(at.x / 27 + 9) - at.y, over: 22)
    }

    private static func ease(_ inside: CGFloat, over length: CGFloat) -> Double {
        let t = Double(min(max(inside / length, 0), 1))
        return t * t * (3 - 2 * t)
    }

    /// 一条缓的起伏（0…1），同天空上沿散开用的那一种（`DitherGPU` 的着色器）。
    private static func lump(_ x: CGFloat) -> CGFloat {
        func hash(_ n: CGFloat) -> CGFloat { (sin(n * 91.7) * 43758.5).truncatingRemainder(dividingBy: 1).magnitude }
        let whole = x.rounded(.down), part = x - whole
        return hash(whole) + (hash(whole + 1) - hash(whole)) * part * part * (3 - 2 * part)
    }
}
