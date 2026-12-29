import SwiftUI

/// 还在长的那几行与笔尖：盖在 `Text` 上的几格画布逐帧画（Mac 上 `UnveiledRuns`，iOS 上 `RevealingColumn`），用 `Text` 自己排好的行，与它画的同一处、同一套字形。
nonisolated struct RevealPainter {
    let frame: RevealFrame
    /// 这一块第一个字在整段话里的位置、最后一个字之后的位置。
    let start: Int
    let end: Int
    let cell: CGFloat
    let hot: Color
    let warm: Color

    /// 画到这一块的框外多远：光晕（外扩 8、模糊 4）与笔尖。画布只画自己框里的，铺得比这一块大这一圈。
    static let bleed: CGFloat = 12

    /// 画布一格多高
    static let tile: CGFloat = 240

    /// 从这一块的顶往下切成一格格，还有字在长的那几格的顶。一格的位置与大小从不变；回答再长，逐帧画的也只有眼下这几格。
    static func tiles(over lines: [RevealLine], inked: Int) -> [CGFloat] {
        guard let last = lines.last else { return [] }
        let first = lines.first { $0.end > inked } ?? last
        return Array(stride(from: (first.rect.minY / tile).rounded(.down) * tile, to: last.rect.maxY + 2 * bleed, by: tile))
    }

    /// 对角各点一个看不见的点，这一层画过的地方就一直是整个 `box`。
    /// 系统把每层裁到只包住画过的地方，这块地方一变就换一块新的画面缓存：层当场挪过去、新画面却晚一帧才换上，旧画面整个错开几十点
    /// （macOS 27 录屏逐帧看：代码涌出来时中间空出一两行）；换一块还要主线程向渲染服务登记一次，几十行一起长时一秒停几百毫秒。
    static func pin(_ box: CGRect, in context: GraphicsContext) {
        var unseen = context
        unseen.opacity = 0.001
        let corners = [box.origin, CGPoint(x: box.maxX - 1, y: box.maxY - 1)]
        unseen.fill(Path { path in for corner in corners { path.addRect(CGRect(origin: corner, size: CGSize(width: 1, height: 1))) } }, with: .color(.black))
    }

    /// 笔尖在这一块里：出到了它、还没出过它的末尾，笔尖还没淡完。
    var penHere: Bool { frame.pen > 0 && Double(start) < frame.head && frame.head <= Double(end) + 1 }

    /// 在顶为 `top` 的这一格画布上画各段没画的那些行（有字在 `inked` 之后的）。
    func draw(_ lines: [RevealLine], inked: Int, from top: CGFloat, on canvas: GraphicsContext, size: CGSize) {
        let t = frame.t, head = frame.head, developed = frame.developed
        let growing = lines.filter { $0.end > inked && Double($0.base + $0.low) < head }
        let here = growing.filter { $0.rect.minY < top + size.height && $0.rect.maxY + 2 * Self.bleed > top }
        guard penHere || !here.isEmpty else { return }
        Self.pin(CGRect(origin: .zero, size: size), in: canvas)
        var page = canvas
        page.translateBy(x: Self.bleed, y: Self.bleed - top)
        for item in here {
            var context = page
            context.translateBy(x: 0, y: item.top)
            if Double(item.base + item.high) < developed {
                context.draw(item.line)
                continue
            }
            for run in item.line {
                for slice in run {
                    guard let index = slice.characterIndices.first.map({ item.base + $0.offset }), let p = frame.clock.progress(index, at: t) else { continue }
                    if p >= 1 {
                        context.draw(slice)
                    } else {
                        var glyph = context
                        develop(slice, p, in: &glyph)
                    }
                }
            }
        }
        guard penHere, let last = growing.last ?? lines.last(where: { $0.end <= inked }) else { return }
        let tip = last.line.lazy.flatMap(\.self).last { slice in slice.characterIndices.first.map { Double(last.base + $0.offset) < head } ?? false }
        if let tip { pen(after: tip.typographicBounds.rect.offsetBy(dx: 0, dy: last.top), in: &page) }
    }

    /// 浮上来、网点聚成实心、从玫红经紫冷却回字自己的颜色，刚落下那一下带一点光。
    private func develop(_ slice: Text.Layout.RunSlice, _ p: Double, in context: inout GraphicsContext) {
        let rise = Self.smooth(p / 0.4), cover = Self.smooth(p / 0.45), heat = 1 - Self.smooth(p / 0.32), glow = 1 - Self.smooth(p / 0.22)
        let rect = slice.typographicBounds.rect.insetBy(dx: -2, dy: -2)
        context.translateBy(x: 0, y: (1 - rise) * 3)
        if glow > 0 {
            var halo = context
            halo.opacity = 0.32 * glow
            halo.addFilter(.blur(radius: 4))
            halo.drawLayer { layer in
                layer.draw(slice)
                layer.blendMode = .sourceAtop
                layer.fill(Path(rect.insetBy(dx: -8, dy: -8)), with: .color(hot))
            }
        }
        if rise < 1 { context.addFilter(.blur(radius: (1 - rise) * 1.5)) }
        context.drawLayer { layer in
            if cover < 1 { layer.clip(to: Self.dots(covering: rect, level: cover, cell: cell)) }
            layer.draw(slice)
            guard heat > 0 else { return }
            layer.blendMode = .sourceAtop
            layer.opacity = min(1, heat * 2)
            layer.fill(Path(rect), with: .color(heat > 0.5 ? warm.mix(with: hot, by: (heat - 0.5) * 2) : warm))
        }
    }

    private func pen(after glyph: CGRect, in context: inout GraphicsContext) {
        let height = glyph.height * 0.78, bar = CGRect(x: glyph.maxX + 1.5, y: glyph.midY - height / 2 + 0.5, width: 1.5, height: height)
        var caret = context
        caret.opacity = 0.55 * frame.pen
        caret.fill(Capsule().path(in: bar), with: .color(warm))
    }

    private static func smooth(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 格子对齐排版的原点，跨字连成一片（`Halftone`）。
    private static func dots(covering rect: CGRect, level: Double, cell: CGFloat) -> Path {
        var path = Path()
        let x0 = Int((rect.minX / cell).rounded(.down)), x1 = Int((rect.maxX / cell).rounded(.up))
        let y0 = Int((rect.minY / cell).rounded(.down)), y1 = Int((rect.maxY / cell).rounded(.up))
        for y in y0..<y1 {
            for x in x0..<x1 where Halftone.bayer(x, y) < level {
                path.addRect(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell))
            }
        }
        return path
    }
}
