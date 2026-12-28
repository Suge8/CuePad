#if DEBUG
import CueStore
import SwiftUI

struct DotSheet: View {
    var body: some View {
        ScrollView {
            HStack(spacing: 0) {
                DotColumn().withPalette().environment(\.colorScheme, .light)
                DotColumn().withPalette().environment(\.colorScheme, .dark)
            }
        }
        .defaultScrollAnchor(DebugScene.args.layoutOpts.sheetEnd ? .bottom : .top)
        .background(Palette(dark: false).paper)
    }
}

private struct DotColumn: View {
    @Environment(\.palette) private var palette

    private static let sides: [CGFloat] = [10, 12, 14, 16, 18, 20]
    private static let zoom: CGFloat = 3
    private static let pitch: CGFloat = 64
    private static let card = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ForEach([SessionShown.Status.asking, .awaitsReply], id: \.self) { status in
                    StateGrain(shown: SessionShown(status: status), words: [CGRect(x: 20, y: 20, width: 84, height: 18), CGRect(x: 196, y: 20, width: 84, height: 18), CGRect(x: 20, y: 46, width: 128, height: 28)], radius: Radius.field, card: Self.card)
                        .frame(width: 300, height: 148)
                }
            }
            row(Text(verbatim: "")) { side in Text(verbatim: "\(Int(side))").font(.system(size: 11)).foregroundStyle(palette.ink2) }
            ForEach(Self.statuses, id: \.1) { name, status in
                let shown = SessionShown(status: status)
                HStack(spacing: 18) {
                    row(Text(verbatim: name).foregroundStyle(shown.labelTint(palette))) { side in
                        StateDot(shown: shown, side: side).scaleEffect(Self.zoom)
                    }
                    ForEach([AgentKind.pi, .claudeCode, .codex, .opencode, .grok], id: \.self) { AgentGrain(agent: .known($0), shown: shown, side: 17) }
                }
            }
        }
        .padding(16)
        .background(palette.paper)
    }

    private func row(_ name: Text, @ViewBuilder _ mark: @escaping (CGFloat) -> some View) -> some View {
        HStack(spacing: 10) {
            name.font(.system(size: 13, weight: .semibold)).frame(width: 148, alignment: .leading)
            ForEach(Self.sides, id: \.self) { side in mark(side).frame(width: side * Self.zoom, height: Self.pitch) }
        }
    }

    private static let statuses: [(String, SessionShown.Status)] = [
        ("工作中（各种在做的）", .working(.thinking)),
        ("Cue 在替你答", .cueAsking),
        ("准备送出", .delivery(.preparing(""))),
        ("送达中", .delivery(.inTransit(.sending))),
        ("送达未确认", .delivery(.inTransit(.unconfirmed))),
        ("已送达", .delivery(.delivered)),
        ("没能送达", .delivery(.failed(.reported(DeliveryRequest.unexplainedFailure)))),
        ("等你回答", .asking),
        ("出错", .failed(.other)),
        ("被打断", .interrupted),
        ("新回复（留给你）", .awaitsReply),
        ("新回复（没读）", .unread),
        ("空闲", .idle),
        ("歇着（Cue 值班）", .resting),
        ("新开的会话", .fresh),
        ("已休眠", .ended),
        ("状态未确认", .unknown),
        ("Mac 没开", .offline(mac: "Mac")),
    ]
}
#endif
