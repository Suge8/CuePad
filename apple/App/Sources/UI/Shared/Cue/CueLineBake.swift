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

    private struct Key: Hashable {
        let beat: CueBeat
        let tier: CueLine.Tier
    }

    @MainActor private static var cache: [Key: Task<CueLineBake, Never>] = [:]
    /// 一次只烘一份：同屏几拍几档一起要时，各自那一圈的样子不同时堆在内存里
    @MainActor private static var queue: Task<Void, Never>?

    @MainActor static func of(_ beat: CueBeat, tier: CueLine.Tier) async -> CueLineBake {
        let key = Key(beat: beat, tier: tier)
        if let bake = cache[key] { return await bake.value }
        let previous = queue
        let bake = Task.detached(priority: .userInitiated) {
            await previous?.value
            return CueLineBake(beat, tier: tier)
        }
        cache[key] = bake
        queue = Task { _ = await bake.value }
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
            return abs(p[.ringRadiusX] / base[.ringRadiusX] - 1) > 0.1 || abs(p[.ringRadiusY] / base[.ringRadiusY] - 1) > 0.1
        }
    }

    /// 逐帧取完就只留数：形状一圈都没变的笔不留路径，同一串框的笔共用一条变换、一条不透明度
    private init(_ beat: CueBeat, tier: CueLine.Tier) {
        let base = CueLine.still(of: beat), loop = CueLine.loop(beat), bakedRing = Self.bakesRing(beat, tier: tier)
        let count = Int((loop * Double(LoopLayer.frameRate)).rounded())
        let still = CueLine.drawing(base, base: base, tier: tier, bakedRing: bakedRing)
        let chains = Array(Set(still.pieces.map(\.chain)))
        var transforms = [[CATransform3D]](repeating: [], count: chains.count), opacities = [[Double]](repeating: [], count: chains.count)
        var paths = [[CGPath]?](repeating: nil, count: still.pieces.count)
        var trims = [[ClosedRange<Double>]](repeating: [], count: still.pieces.count)
        var widths = still.pieces.map { [[Double]](repeating: [], count: $0.strokes.count) }
        for k in 0...count {
            let frame = CueLine.drawing(CueLine.live(beat, Double(k) / Double(count) * loop), base: base, tier: tier, bakedRing: bakedRing)
            for (c, chain) in chains.enumerated() {
                transforms[c].append(CATransform3DMakeAffineTransform(frame.transform(chain)))
                opacities[c].append(frame.opacity(chain))
            }
            for (i, piece) in frame.pieces.enumerated() {
                if paths[i] != nil {
                    paths[i]!.append(piece.path)
                } else if piece.path != still.pieces[i].path {
                    paths[i] = Array(repeating: still.pieces[i].path, count: k) + [piece.path]
                }
                trims[i].append(piece.trim)
                for s in piece.strokes.indices { widths[i][s].append(piece.strokes[s].width) }
            }
        }
        let close = { (a: Double, b: Double) in abs(a - b) < 1e-4 }
        let holders = chains.indices.map { c in
            [Self.track("transform", transforms[c], loop, same: CATransform3DEqualToTransform), Self.track("opacity", opacities[c], loop, same: close)].compactMap(\.self)
        }
        var tracks: [Track] = [], pathed: [String] = []
        for (i, piece) in still.pieces.enumerated() {
            let path = paths[i].flatMap { Self.track("path", $0, loop, same: ==) }
            if path != nil { pathed.append(piece.id) }
            let start = Self.track("strokeStart", trims[i].map(\.lowerBound), loop, same: close, discrete: true)
            let end = Self.track("strokeEnd", trims[i].map(\.upperBound), loop, same: close, discrete: true)
            let strokes = Self.strokes(piece).indices.map { s in
                [path, start, end, piece.strokes.isEmpty ? nil : Self.track("lineWidth", widths[i][s], loop, same: close)].compactMap(\.self)
            }
            tracks.append(Track(holder: holders[chains.firstIndex(of: piece.chain)!], strokes: strokes))
        }
        (self.loop, self.tracks, self.pathed) = (loop, tracks, pathed)
    }

    /// 一笔画几层：每道描边一层，只填色的（折着的耳朵）一层
    static func strokes(_ piece: CueLine.Piece) -> [CueLine.Stroke?] { piece.strokes.isEmpty ? [nil] : piece.strokes }

    /// 一圈都一样的不放。discrete：逐帧跳、不在两帧之间插：露出的那截（环的缺口）插出来的中间值会让一段收到只剩线帽时
    /// 与它接着的那段错开，在缺口边上留一个孤零零的点；按帧取的值里这种情形已经整段不画（`CueLine.visible`）
    private static func track<T>(_ key: String, _ values: [T], _ loop: Double, same: (T, T) -> Bool, discrete: Bool = false) -> CAAnimation? {
        guard values.contains(where: { !same($0, values[0]) }) else { return nil }
        let animation = CAKeyframeAnimation(keyPath: key)
        // 逐帧跳时最后一帧就是第一帧（一圈接回去），去掉它，关键时刻比值多一个（末尾的 1）
        let shown = discrete ? Array(values.dropLast()) : values
        animation.values = shown.map { value -> Any in
            switch value {
            case let t as CATransform3D: NSValue(caTransform3D: t)
            default: value
            }
        }
        if discrete {
            animation.calculationMode = .discrete
            animation.keyTimes = (0...shown.count).map { NSNumber(value: Double($0) / Double(shown.count)) }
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
