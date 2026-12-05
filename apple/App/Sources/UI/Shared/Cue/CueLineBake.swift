import QuartzCore

/// 一拍一档烘成的一圈关键帧：每笔一组 CA 动画（框合起来的变换、不透明度、露出的那截、线宽，真变形状的才有路径），
/// 一圈长 `CueLine.loop`、30 帧/秒。同一拍同一档只烘一次，同屏几只共用（`add` 时 CA 各拷一份，关键帧数组共用）。
/// 模型值是静止的那一刻（`CueLine.still`），所以不放动画时与 `CueLineFace` 画的一样。
struct CueLineBake {
    struct Track {
        var holder: [CAAnimation] = []
        /// 每笔一组（路径、露出的那截、线宽），按 `Piece.strokes` 的顺序
        var strokes: [[CAAnimation]] = []
    }

    let still: CueLine.Drawing
    let loop: Double
    let tracks: [Track]
    /// 哪几笔烘了路径（形状真在变），量开销时单列
    let pathed: [String]

    @MainActor private static var cache: [String: CueLineBake] = [:]

    @MainActor static func of(_ beat: CueBeat, tier: CueLine.Tier) -> CueLineBake {
        let key = "\(beat)-\(tier.width)"
        if let bake = cache[key] { return bake }
        let bake = CueLineBake(beat, tier: tier)
        cache[key] = bake
        return bake
    }

    private init(_ beat: CueBeat, tier: CueLine.Tier) {
        let base = CueLine.still(of: beat), loop = CueLine.loop(beat)
        let count = Int((loop * Double(LoopLayer.frameRate)).rounded())
        let params = (0...count).map { CueLine.live(beat, Double($0) / Double(count) * loop) }
        // 环的半径变得多（没事时呼啦圈前后倾）：放缩放会把线宽也压扁，改烘路径
        let bakedRing = params.contains { abs($0[.rRx] / base[.rRx] - 1) > 0.1 || abs($0[.rRy] / base[.rRy] - 1) > 0.1 }
        let still = CueLine.drawing(base, base: base, tier: tier, bakedRing: bakedRing)
        let frames = params.map { CueLine.drawing($0, base: base, tier: tier, bakedRing: bakedRing) }
        var tracks: [Track] = [], pathed: [String] = []
        for (i, piece) in still.pieces.enumerated() {
            var track = Track()
            let pieces = frames.map { $0.pieces[i] }
            if let a = Self.track("transform", frames.map { CATransform3DMakeAffineTransform($0.transform(piece.chain)) }, loop, same: CATransform3DEqualToTransform) {
                track.holder.append(a)
            }
            if let a = Self.track("opacity", frames.map { f in piece.chain.reduce(1.0) { $0 * (f.places[$1]?.opacity ?? 1) } }, loop, same: { abs($0 - $1) < 1e-4 }) {
                track.holder.append(a)
            }
            let path = Self.track("path", pieces.map(\.path), loop, same: ==)
            if path != nil { pathed.append(piece.id) }
            let start = Self.track("strokeStart", pieces.map(\.trim.lowerBound), loop, same: { abs($0 - $1) < 1e-4 })
            let end = Self.track("strokeEnd", pieces.map(\.trim.upperBound), loop, same: { abs($0 - $1) < 1e-4 })
            for s in Self.strokes(piece).indices {
                let width = piece.strokes.isEmpty ? nil : Self.track("lineWidth", pieces.map { $0.strokes[s].width }, loop, same: { abs($0 - $1) < 1e-3 })
                track.strokes.append([path, start, end, width].compactMap(\.self))
            }
            tracks.append(track)
        }
        (self.still, self.loop, self.tracks, self.pathed) = (still, loop, tracks, pathed)
    }

    /// 一笔画几层：每道描边一层，只填色的（折着的耳朵）一层
    static func strokes(_ piece: CueLine.Piece) -> [CueLine.Stroke?] { piece.strokes.isEmpty ? [nil] : piece.strokes }

    /// 一圈都一样的不放
    private static func track<T>(_ key: String, _ values: [T], _ loop: Double, same: (T, T) -> Bool) -> CAAnimation? {
        guard values.contains(where: { !same($0, values[0]) }) else { return nil }
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values.map { value -> Any in
            switch value {
            case let t as CATransform3D: NSValue(caTransform3D: t)
            default: value
            }
        }
        animation.duration = loop
        return animation
    }

    /// 在想的光环：锥形渐变的色标放在环上均匀的 N 个点（按环心的方位角，椭圆上均匀的参数在方位角上不均匀），颜色一圈圈往前流
    static func thinkingStops(rx: Double, ry: Double, count: Int) -> [NSNumber] {
        (0...count).map { i in
            guard i < count else { return 1 }
            let t = Double(i) / Double(count) * CueLine.tau
            let a = atan2(ry * sin(t), rx * cos(t))
            return NSNumber(value: (a < 0 ? a + CueLine.tau : a) / CueLine.tau)
        }
    }
}
