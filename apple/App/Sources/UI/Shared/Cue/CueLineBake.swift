import QuartzCore

/// 一拍一档烘成的一圈关键帧：每笔一组 CA 动画（框合起来的变换、不透明度、露出的那截、线宽，真变形状的才有路径），
/// 一圈长 `CueLine.loop`、30 帧/秒。用到哪拍哪档才烘、在后台烘（`of`），同屏几只共用（`add` 时 CA 各拷一份，关键帧数组共用）；
/// 烘好之前那只先停在静止的那一刻（`still`，同步算、很便宜），所以不挡首帧。
/// 小头像（`Tier.rigid`）只放刚体变换与眨眼：形状不变的那套参数画，环、腿、眉的伸缩靠框缩放。
nonisolated struct CueLineBake: @unchecked Sendable {
    struct Track {
        var holder: [CAAnimation] = []
        /// 每笔一组（路径、露出的那截、线宽），按 `strokes(piece)` 的顺序
        var strokes: [[CAAnimation]] = []
    }

    let loop: Double
    let tracks: [Track]
    /// 哪几笔烘了路径（形状真在变），量开销时单列
    let pathed: [String]

    @MainActor private static var cache: [String: Task<CueLineBake, Never>] = [:]

    @MainActor static func of(_ beat: CueBeat, tier: CueLine.Tier) async -> CueLineBake {
        let key = "\(beat)-\(tier.width)"
        if let bake = cache[key] { return await bake.value }
        let bake = Task.detached(priority: .userInitiated) { CueLineBake(beat, tier: tier) }
        cache[key] = bake
        return await bake.value
    }

    /// 静止的那一刻：各层的模型值，烘好的动画从这里起放
    static func still(_ beat: CueBeat, tier: CueLine.Tier) -> CueLine.Drawing {
        let base = CueLine.still(of: beat)
        return CueLine.drawing(base, base: base, tier: tier, bakedRing: bakesRing(beat, tier: tier))
    }

    /// 环的半径变得多（没事时呼啦圈前后倾）：放缩放会把线宽也压扁，改烘路径；小头像照样放缩放
    private static func bakesRing(_ beat: CueBeat, tier: CueLine.Tier) -> Bool {
        let base = CueLine.still(of: beat), loop = CueLine.loop(beat)
        return !tier.rigid && stride(from: 0, through: loop, by: 1 / Double(LoopLayer.frameRate)).contains { t in
            let p = CueLine.live(beat, t)
            return abs(p[.rRx] / base[.rRx] - 1) > 0.1 || abs(p[.rRy] / base[.rRy] - 1) > 0.1
        }
    }

    private init(_ beat: CueBeat, tier: CueLine.Tier) {
        let base = CueLine.still(of: beat), loop = CueLine.loop(beat), bakedRing = Self.bakesRing(beat, tier: tier)
        let count = Int((loop * Double(LoopLayer.frameRate)).rounded())
        let still = CueLine.drawing(base, base: base, tier: tier, bakedRing: bakedRing)
        let frames = (0...count).map { CueLine.drawing(CueLine.live(beat, Double($0) / Double(count) * loop), base: base, tier: tier, bakedRing: bakedRing) }
        var tracks: [Track] = [], pathed: [String] = []
        for (i, piece) in still.pieces.enumerated() {
            var track = Track()
            let pieces = frames.map { $0.pieces[i] }
            if let a = Self.track("transform", frames.map { CATransform3DMakeAffineTransform($0.transform(piece.chain)) }, loop, same: CATransform3DEqualToTransform) {
                track.holder.append(a)
            }
            if let a = Self.track("opacity", frames.map { $0.opacity(piece.chain) }, loop, same: { abs($0 - $1) < 1e-4 }) {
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
        (self.loop, self.tracks, self.pathed) = (loop, tracks, pathed)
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

    /// 环那一笔的渐变铺多大：以环心（这笔坐标的原点）为中心、盖住整笔的方块
    static func box(_ piece: CueLine.Piece) -> CGRect {
        let b = piece.path.boundingBoxOfPath, width = piece.strokes.map(\.width).max() ?? 0
        let reach = max(abs(b.minX), abs(b.maxX), abs(b.minY), abs(b.maxY)) + width
        return CGRect(x: -reach, y: -reach, width: 2 * reach, height: 2 * reach)
    }
}
