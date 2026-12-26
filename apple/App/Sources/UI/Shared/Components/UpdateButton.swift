import CueSync
import SwiftUI

/// 更新钮：侧栏底下那排（手机在页头那一排）。Mac 上一有新版就出现，在下时在原处转着，下好长成"新版已就绪"；
/// 点了在等会断的会话做完、没下成，或这台旧到停了同步时也在。点开挨着它长出气泡，主钮就是下一步。平时不占位，不弹窗。
struct UpdateButton: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detail = BubbleSwitch(open: DebugHooks.updateOpen)

    var body: some View {
        let offer = UpdateOffer(services)
        ZStack {
            if let offer {
                Button { detail.toggle() } label: { UpdateGlyph(offer: offer) }
                    .help(Text(offer.title))
                    .accessibilityLabel(Text(offer.title))
                    .bubble($detail) { UpdateDetail(offer: offer) { detail.open = false } }
                    .transition(Motion.pop(reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion), value: offer)
    }
}

private struct UpdateGlyph: View {
    let offer: UpdateOffer
    @Environment(\.palette) private var palette

    var body: some View {
        Label { Text(verbatim: String(localized: offer.title)) } icon: {
            ZStack {
                switch offer {
                #if os(macOS)
                case .update(let state, _) where state.busy: DownloadMark().transition(Self.grows)
                case .update(.failed, _): Image(.updates).foregroundStyle(palette.failure).transition(Self.grows)
                #endif
                default: Image(.updates).foregroundStyle(offer.blocksSync ? palette.waiting : palette.signature).transition(Self.grows)
                }
            }
        }
    }

    /// 转着的圈收进徽章的圈里：下好那一刻是同一个圈长实了
    private static let grows = AnyTransition.opacity.combined(with: .scale(scale: 0.7))
}

#if os(macOS)
/// 在下：徽章的圈换成转着的圈，箭头留在里面（同一个图形的两半，下好时合回徽章）。
private struct DownloadMark: View {
    @Environment(\.palette) private var palette
    @LoopsPlay private var spins
    private static let side: CGFloat = 16

    var body: some View {
        ZStack {
            if spins {
                LoopLayer(kind: .orbit, color: palette.signature)
            } else {
                let width = Self.side * 0.14
                Circle().stroke(palette.track, lineWidth: width)
                    .overlay { Circle().trim(from: 0, to: 0.3).stroke(palette.signature, style: StrokeStyle(lineWidth: width, lineCap: .round)) }
                    .padding(width / 2)
            }
            Image(.toLatest).font(Glyph.at(Self.side * 0.56)).foregroundStyle(palette.signature)
        }
        .frame(width: Self.side, height: Self.side)
    }
}
#endif

/// 更新钮此刻代表的事，从更新器（Mac）与同步状态推出来，不另存。
enum UpdateOffer: Equatable {
    #if os(macOS)
    case update(UpdateService.State, blocksSync: Bool)
    #endif
    /// 这台旧到停了同步，新版还没下好（手机：去 TestFlight 更新）
    case behind

    init?(_ services: AppServices) {
        let behind = services.syncing.state.status == .outdated
        #if os(macOS)
        if services.updates.state.version != nil {
            self = .update(services.updates.state, blocksSync: behind)
            return
        }
        #endif
        guard behind else { return nil }
        self = .behind
    }

    var blocksSync: Bool {
        switch self {
        #if os(macOS)
        case .update(_, let blocks): blocks
        #endif
        case .behind: true
        }
    }

    var title: LocalizedStringResource {
        switch self {
        #if os(macOS)
        case .update(let state, _): state.title
        #endif
        case .behind: "这台的 CuePad 要更新"
        }
    }
}

private struct UpdateDetail: View {
    let offer: UpdateOffer
    let close: () -> Void
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text(verbatim: String(localized: offer.title)).font(Typography.secondaryBold).foregroundStyle(palette.ink)
                // 没下成的原因是系统的原话，可能很长：按这个宽折行，不撑宽气泡（气泡按理想尺寸量，`idealWidth` 让字在量的时候就按它折）
                ForEach(lines, id: \.self) {
                    Text($0).font(Typography.meta).foregroundStyle(palette.ink2).frame(idealWidth: 280, alignment: .leading)
                }
            }
            if let step {
                Button(step) {
                    close()
                    act()
                }
                .buttonStyle(ControlButtonStyle(kind: .primary, size: .compact))
            }
        }
        .fixedSize()
        .padding(Spacing.block)
    }

    private var lines: [String] {
        var lines: [String] = []
        switch offer {
        #if os(macOS)
        case .update(let state, _):
            if let version = state.version { lines.append("CuePad \(version.name)") }
            switch state {
            case .failed(_, let reason, _): lines.append(reason)
            case .available, .downloading(_, .some): lines.append(String(localized: "下好后自动重启"))
            case .downloading(_, nil): lines.append(String(localized: "下好了在这里装，不装就在退出时自动装"))
            case .waiting: lines.append(String(localized: "它们空下来就自动重启更新"))
            default: break
            }
        #endif
        case .behind: lines.append(String(localized: "别的设备已用新版，这台更新后接着同步"))
        }
        #if os(macOS)
        if case .update(_, true) = offer { lines.append(String(localized: "更新后接着同步")) }
        if offer == .behind { lines.append(String(localized: "新版下好后在这里装")) }
        #endif
        return lines
    }

    private var step: LocalizedStringResource? {
        switch offer {
        #if os(macOS)
        case .update(let state, _): state.step
        case .behind: nil
        #else
        case .behind: "在 TestFlight 里更新"
        #endif
        }
    }

    private func act() {
        #if os(macOS)
        services.updates.act()
        #else
        openURL(SyncSummary.update)
        #endif
    }
}

#if os(macOS)
/// 更新走到哪一步怎么说、下一步是什么：侧栏底下的更新钮与设置的"更新"同一份。
extension UpdateService.State {
    var title: LocalizedStringResource {
        switch self {
        case .idle: "还没检查更新"
        case .checking: "正在检查更新"
        case .latest: "已是最新版本"
        case .unreachable: "检查更新没成功"
        case .available: "有新版"
        case .downloading(_, let fraction?): "正在下载新版 \(fraction.formatted(.percent.precision(.fractionLength(0))))"
        case .downloading(_, nil): "正在下载新版"
        case .preparing: "正在准备新版"
        case .failed: "新版没下载成"
        case .ready: "新版已就绪"
        case .waiting(_, let busy): "等 \(busy) 个 Agent 做完再装"
        }
    }

    /// `UpdateService.act` 做的那一步；在下、在准备时没有
    var step: LocalizedStringResource? {
        switch self {
        case .idle, .checking, .latest, .unreachable: "检查更新"
        case .available: "更新并重启"
        case .failed: "重试"
        case .ready: "重启更新"
        case .waiting: "现在就装"
        case .downloading, .preparing: nil
        }
    }

    var busy: Bool {
        switch self {
        case .checking, .downloading, .preparing: true
        default: false
        }
    }
}
#endif
