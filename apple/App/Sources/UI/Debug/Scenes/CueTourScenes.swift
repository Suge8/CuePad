#if DEBUG
import SwiftUI

/// 头像的验收台，64pt 名牌那么大的与最大的展示位（设置里的 112pt）并排：cuetour 八拍走一圈、0.25 秒内连改两次道、停着待机十秒；
/// cuepairs 常见的换拍逐对来回；cuestill 七张停稳并排、不待机（逐像素比对用）；cueidle 一直没事，看常驻的动作；
/// cuesheet 八拍 × 四档（112、48、32、16pt）停稳的表，排法同原型的 sheet.html，并排比对；
/// cuecast 八拍并排同时待机（大的、32pt 的各一组），判各拍的动法分不分得出；
/// cuenap 两只 32pt 休眠的（同 Cue 页顶栏与标签栏那两只），不压在玻璃底下，量它们自己的常驻开销；
/// cuestir 112pt 与 48pt 并排没事着，轮流对三件事反应：发出一句、欸？、打字（直接记 `CueWatch.stir`）；
/// cueresume 一只 112pt 在想的，每 2 秒在停（`LoopsPlay` 为假）与放之间切换，看开动那一刻与停着的样子接不接得上；
/// cuewalk 只一只 112pt 的，八拍走一圈、每拍停 2.5 秒，与原型的 walk.mp4 对；
/// cuelife 正常用一圈：打字、发出一句、在想、有会话等你、做完（打字与发出走真的 `CueWatch`，拍与"等你"是排好的）。
/// cuetour、cuepairs、cuewalk、cuelife 循环放，录屏从哪一刻起都录得到一整圈。
extension DebugSceneEntry {
    static let cueTour = DebugSceneEntry("cuetour", "cuepairs", "cuestill", "cueidle", "cuelife", "cuecast", "cuesheet", "cuewalk", "cuenap", "cuestir", "cueresume", overlay: { workspace in
        #if os(macOS)
        AnyView(CueTourStage(script: DebugScene.scene ?? "", cue: workspace.cue).modifier(PaletteProvider()))
        #else
        AnyView(CueTourStage(script: DebugScene.scene ?? "", cue: workspace.cue))
        #endif
    })
}

private struct CueTourStage: View {
    let script: String
    let cue: CueWatch
    @Environment(\.palette) private var palette
    @State private var beat = CueBeat.resting
    @State private var label = ""

    var body: some View {
        Group {
            if script == "cuecast" {
                VStack(spacing: 28) {
                    ForEach([CueAvatar.Size.hero, .row], id: \.self) { size in
                        // iPhone 上大的一行两只，放得下
                        let across = size == .hero && Self.narrow ? 2 : 4
                        ForEach(stride(from: 0, to: CueBeat.allCases.count, by: across).map { Array(CueBeat.allCases[$0..<$0 + across]) }, id: \.self) { beats in
                        HStack(spacing: size == .row ? 56 : 16) {
                            ForEach(beats, id: \.self) { beat in
                                VStack(spacing: 6) {
                                    CueAvatar(beat, size: size, plate: false, cue: cue)
                                    if size == .row { Text(beat.rawValue).font(.system(size: 11).monospaced()).foregroundStyle(palette.ink2) }
                                }
                            }
                        }
                        }
                    }
                }
            } else if script == "cuesheet" {
                let sizes: [CueAvatar.Size] = [.heroLarge, .header, .row, .inline]
                HStack(alignment: .top, spacing: 64) {
                    ForEach([Array(CueBeat.allCases.prefix(4)), Array(CueBeat.allCases.suffix(4))], id: \.self) { beats in
                        Grid(horizontalSpacing: 32, verticalSpacing: 0) {
                            GridRow {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                ForEach(sizes, id: \.self) { Text(verbatim: "\(Int($0.side))pt").font(.system(size: 12)).foregroundStyle(palette.ink3) }
                            }
                            ForEach(beats, id: \.self) { beat in
                                GridRow {
                                    Text(beat.rawValue).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink).gridColumnAlignment(.leading)
                                    ForEach(sizes, id: \.self) { CueAvatar(beat, size: $0, plate: false) }
                                }
                                .frame(height: 140)
                            }
                        }
                    }
                }
                .environment(\.pageShown, false)
            } else if script == "cuestill" {
                VStack(spacing: 8) {
                    ForEach([CueBeat.resting, .thinking, .delegating, .waiting, .done, .failed, .away], id: \.self) { beat in
                        HStack(spacing: 16) {
                            CueAvatar(beat, size: .heroLarge, plate: false)
                            CueAvatar(beat, size: .card)
                            CueAvatar(beat, size: .row)
                        }
                    }
                }
                // 停稳的样子：不待机（`LoopsPlay` 为假），与 `CueLineFace` 画的逐像素比
                .environment(\.pageShown, false)
            } else if script == "cuenap" {
                HStack(spacing: 48) {
                    CueAvatar(.away, size: .row)
                    CueAvatar(.away, size: .row, plate: false)
                }
            } else if script == "cuestir" {
                VStack(spacing: 16) {
                    HStack(alignment: .bottom, spacing: 40) {
                        CueAvatar(.resting, size: .heroLarge, plate: false, cue: cue)
                        CueAvatar(.resting, size: .header, plate: false, cue: cue)
                    }
                    Text(label).font(.system(size: 13, weight: .semibold).monospaced()).foregroundStyle(palette.ink2)
                }
                .task { await stirs() }
            } else if script == "cueresume" {
                CueAvatar(.thinking, size: .heroLarge, plate: false, cue: cue)
                    .environment(\.pageShown, label != "停")
                    .task {
                        while !Task.isCancelled {
                            label = label == "停" ? "放" : "停"
                            try? await Task.sleep(for: .seconds(2))
                        }
                    }
            } else if script == "cuewalk" {
                CueAvatar(beat, size: .heroLarge, plate: false, cue: cue).task { await run() }
            } else {
                VStack(spacing: 16) {
                    HStack(alignment: .bottom, spacing: 32) {
                        CueAvatar(beat, size: .card, cue: cue)
                        CueAvatar(beat, size: .heroLarge, plate: false, cue: cue)
                    }
                    Text(label).font(.system(size: 13, weight: .semibold).monospaced()).foregroundStyle(palette.ink2)
                }
                .task { await run() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.desk)
    }

    private func run() async {
        let tour: [CueBeat] = [.hearing, .thinking, .delegating, .waiting, .done, .failed, .away, .resting]
        let pairs: [(CueBeat, CueBeat)] = [(.resting, .thinking), (.thinking, .delegating), (.delegating, .waiting), (.waiting, .thinking), (.thinking, .done),
                                           (.done, .resting), (.thinking, .failed), (.failed, .resting), (.resting, .away), (.resting, .waiting), (.resting, .delegating)]
        while !Task.isCancelled {
            if script == "cuewalk" {
                for next in [CueBeat.resting, .hearing, .thinking, .delegating, .waiting, .done, .failed, .away] { await go(next, "\(next)", hold: 2.5) }
                continue
            }
            await go(.resting, "start", hold: 1.5)
            if script == "cueidle" {
                await go(.resting, "没事", hold: 3600)
            } else if script == "cuelife" {
                await go(.resting, "没事", hold: 3)
                label = "打字"
                for word in ["帮我", "把排序", "改完后", "跑一遍", "测试"] {
                    cue.draft.text += word
                    try? await Task.sleep(for: .seconds(0.45))
                }
                try? await Task.sleep(for: .seconds(1.2))
                cue.draft.text = ""
                cue.sent(CueWatch.Send(at: .now, beat: .resting))
                await go(.resting, "发出一句", hold: 1.2)
                await go(.thinking, "在想", hold: 4)
                cue.stir.mark(.needed)
                await go(.thinking, "有会话等你", hold: 3)
                await go(.done, "做完", hold: 4)
            } else if script == "cuepairs" {
                // 标签与拍同时变：逐帧图按标签变的那一刻对齐
                for (a, b) in pairs {
                    await go(a, "\(a)", hold: 1.2)
                    await go(b, "\(a) → \(b)", hold: 1.6)
                    await go(a, "\(b) → \(a)", hold: 1.6)
                }
            } else {
                for next in tour { await go(next, "\(next)", hold: 2) }
                await go(.thinking, "改道 thinking", hold: 0.12)
                await go(.waiting, "改道 waiting", hold: 0.12)
                await go(.done, "改道 done", hold: 2)
                await go(.resting, "待机 10 秒", hold: 10)
            }
        }
    }

    private func stirs() async {
        while !Task.isCancelled {
            for (event, text) in [(CueLine.Stir.said, "发出一句"), (.needed, "欸？"), (.typed, "打字")] {
                label = ""
                try? await Task.sleep(for: .seconds(1.2))
                label = text
                for _ in 0..<(event == .typed ? 8 : 1) {
                    cue.stir.mark(event)
                    try? await Task.sleep(for: .seconds(0.3))
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    #if os(iOS)
    private static let narrow = true
    #else
    private static let narrow = false
    #endif

    private func go(_ next: CueBeat, _ text: String, hold: Double) async {
        beat = next
        label = text
        try? await Task.sleep(for: .seconds(hold))
    }
}
#endif
