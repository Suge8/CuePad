#if DEBUG
import CueStore
import SwiftUI

struct StateGlyphSheet: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                section("Cue 自己（64 / 48 / 32 / 16）")
                ForEach(CueBeat.allCases, id: \.self) { beat in
                    row(Self.beat(beat), height: 70) {
                        CueAvatar(beat, size: .card)
                        CueAvatar(beat, size: .header)
                        CueAvatar(beat, size: .row)
                        CueAvatar(beat, size: .inline)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 24)
        }
        .defaultScrollAnchor(DebugScene.args.layoutOpts.sheetEnd ? .bottom : .top)
        .background(palette.desk)
        .foregroundStyle(palette.ink)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(palette.ink2).padding(.top, 14)
    }

    private func row(_ name: String, height: CGFloat = 26, @ViewBuilder marks: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(name).font(.system(size: 12)).frame(width: 96, alignment: .leading).lineLimit(1)
            HStack(spacing: 12, content: marks)
        }
        .frame(minHeight: height)
    }

    private static func beat(_ beat: CueBeat) -> String {
        switch beat {
        case .resting: "歇着"
        case .hearing: "在听"
        case .thinking: "在想"
        case .delegating: "等子代理"
        case .waiting: "等你"
        case .done: "做完"
        case .failed: "起不来"
        case .away: "不在"
        }
    }
}
#endif
