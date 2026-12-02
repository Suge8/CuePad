#if os(macOS)
import CueBridge
import CueStore
import SwiftUI

/// 各家 Agent 一排圆钮：接入的实心墨底反白图形，没接入的淡底灰图形，名字在下；点一下接入或断开。
/// 要装、要升级、缺前置的，圆钮右上角一颗琥珀点，点圆钮从它长出气泡，里面是现状与安装、升级或去官网；没装上、出错的是红点。
/// 安装中圆钮里转圈，点它看气泡里走着的表（`InstallClock`）。
/// 那句原因只进气泡、悬停提示与读屏，不进排版：名字区固定两行高，一排的高度不随状态变。
/// 说明合成组标题旁的一个问号（`Help`）。圆钮两端与行区两端顶齐（`DiscRow`），名字居中在各自圆钮下。
struct AgentDock: View {
    var body: some View {
        DiscRow(disc: AgentTile.disc, pitch: AgentTile.width, lineSpacing: Spacing.group) {
            ForEach(AgentKind.allCases) { AgentTile(kind: $0) }
        }
        // 宽处组标题按首行基线对齐；这一组没有字在顶上，让标题对着圆钮的中线
        .alignmentGuide(.firstTextBaseline) { $0[.top] + AgentTile.titleLine }
    }

    struct Help: View {
        var body: some View {
            SettingBubble(title: .verbatim("Agent"), width: 400) {
                Text("接入后，这台 Mac 上的会话记录都能在 CuePad 里翻看，终端里开的也在；对其中一个发话，CuePad 在后台接着它。")
                Text("不接入也能让 CuePad 在后台开会话。")
                Text("CuePad 开的会话都知道用 cuepad 把页面、文档和截图发到你手机上看。")
                ForEach(AgentKind.allCases.filter { !$0.own.isEmpty }) { kind in
                    VStack(alignment: .leading, spacing: Spacing.hair) {
                        Text(verbatim: kind.name).font(Typography.secondaryBold)
                        ForEach(kind.own, id: \.self) { Text($0) }
                    }
                }
            }
        }
    }
}

extension AgentKind {
    /// 只说这一家的几句（问号气泡里按家列出）。
    fileprivate var own: [String] {
        [
            self == .opencode ? String(localized: "CuePad 里只有它在后台开过的 \(name) 会话，终端里开的不会出现。") : nil,
            self == .dsh ? String(localized: "CuePad 里只有它在后台开过的 \(name) 会话，网页与桌面版里开的不会出现。") : nil,
            self == .codex ? String(localized: "Codex 在沙箱里跑命令，写入 CuePad 时会请你批准。") : nil,
            self == .opencode ? String(localized: "会话直连 OpenCode 的后台服务，不用另装。") : nil,
        ].compactMap { $0 }
    }
}

private struct AgentTile: View {
    let kind: AgentKind
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var outcome: Outcome?
    @State private var setup = BubbleSwitch()

    private enum Outcome: Equatable {
        case failed(String)
    }

    nonisolated static let disc: CGFloat = 48
    /// 组标题的基线落在圆钮中线稍下，看着与圆钮居中。
    nonisolated static var titleLine: CGFloat { Spacing.tight + disc / 2 + Spacing.glyph }
    /// 一颗的名字最宽到这里，也是相邻两颗圆钮中线的最小间距。
    nonisolated static let width: CGFloat = 88

    var body: some View {
        let status = services.agents.status(kind)
        let connected = services.isConnected(kind)
        let needsSetup = status.map(Self.needsSetup) == true && !installing
        let (tone, line) = describe(status)
        let dot: Color? = line == nil ? nil : tone == .failure ? palette.failure : needsSetup || tone == .notice ? palette.waiting : nil
        let reason = dot != nil || (tone == .calm && !connected && !needsSetup) ? line : nil
        let opensBubble = needsSetup || installing
        let enabled = opensBubble || status.map(canToggle) == true
        Button {
            if opensBubble { setup.toggle() } else { apply(!connected) }
        } label: {
            VStack(spacing: Spacing.tight) {
                ZStack {
                    Circle().fill(connected ? palette.ink : palette.fill)
                    if installing {
                        Spinner(.small)
                    } else {
                        kind.mark.image.font(Glyph.large).foregroundStyle(connected ? palette.desk : palette.ink3)
                    }
                }
                .frame(width: Self.disc, height: Self.disc)
                .cornerDot(round: true) {
                    if let dot { StatusDot(color: dot, rim: palette.desk).transition(.opacity) }
                }
                Text(verbatim: kind.name).font(Typography.metaBold).foregroundStyle(connected ? palette.ink : palette.ink3)
                    .multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
            }
            .frame(width: Self.width)
            .padding(.vertical, Spacing.tight)
            .opacity(enabled ? 1 : ControlMetrics.disabledOpacity)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.control))
        .disabled(!enabled)
        .help(reason.map { Text($0) } ?? Text(verbatim: ""))
        .bubble($setup) { setupBubble(status, line: line) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Dotted([kind.name] + (dot == nil ? [] : line?.parts ?? [])).spoken))
        .accessibilityValue(connected ? Text("已接入") : Text("未接入"))
        .accessibilityHint(dot == nil ? line.map { Text($0) } ?? Text(verbatim: "") : Text(verbatim: ""))
        .accessibilityAddTraits(opensBubble ? .isButton : .isToggle)
        .accessibilityAction { if enabled { if opensBubble { setup.toggle() } else { apply(!connected) } } }
        .animation(Motion.fade, value: connected)
        .animation(Motion.fade, value: installing)
        .animation(Motion.fade, value: dot)
        .task { await services.agents.detect(kind) }
    }

    @ViewBuilder private func setupBubble(_ status: AgentStatus?, line: Dotted?) -> some View {
        SettingBubble(title: .verbatim(kind.name), width: 320) {
            if let line { Text(line) }
            if let installingSince {
                InstallClock(since: installingSince)
            } else if let status {
                if let prerequisite = status.lacking {
                    Link("去官网", destination: prerequisite.site).settingAction().accessibilityLabel("\(prerequisite.name) 官网")
                } else {
                    Button(kind.facts.upgrades(status.presence) ? "升级" : "安装") { install() }
                    .settingAction()
                    Text("安装、升级在后台运行官方命令：\(kind.facts.installCommand(status.presence))")
                        .font(Typography.meta).foregroundStyle(palette.ink3).alwaysSelectable()
                }
            }
        }
    }

    private func canToggle(_ status: AgentStatus) -> Bool {
        services.agents.integration.touches(kind) && (status.isAvailable || services.isConnected(kind))
    }

    private static func needsSetup(_ status: AgentStatus) -> Bool {
        switch status.presence {
        case .found, .unresponsive: false
        case .tooOld, .notFound: true
        }
    }

    private var installingSince: Date? { if case .installing(let since) = services.agents.jobs[kind] { since } else { nil } }
    private var installing: Bool { installingSince != nil }

    private func describe(_ status: AgentStatus?) -> (StatusTone, Dotted?) {
        if case .failed(let message) = outcome { return (.failure, Dotted(message)) }
        if installing { return (.calm, Dotted(AgentLine.installing)) }
        if let status, Self.needsSetup(status) {
            if case .failed(let why) = services.agents.jobs[kind] { return (.failure, Dotted(AgentLine.notInstalled(why))) }
            if let prerequisite = status.lacking { return (.notice, Dotted(AgentLine.needs(prerequisite))) }
        }
        return AgentLine.of(kind, status, connected: services.isConnected(kind), touches: services.agents.integration.touches(kind))
    }

    private func apply(_ on: Bool) {
        outcome = nil
        if on { services.connectAgents([kind]) } else { services.disconnectAgent(kind) }
    }

    private func install() {
        outcome = nil
        let services = services, kind = kind
        Task {
            do { try await services.installAgent(kind) } catch { outcome = .failed(error.localizedDescription) }
        }
    }
}

/// 官方安装脚本不报进度（装一家要几分钟）：给一只走着的表，看得出没卡住。
struct InstallClock: View {
    let since: Date
    @Environment(\.palette) private var palette

    var body: some View {
        Text(since, style: .timer).font(Typography.secondary).foregroundStyle(palette.ink2).accessibilityHidden(true)
    }
}

enum AgentLine {
    static var installing: String { String(localized: "安装中，可能要几分钟") }
    static func notInstalled(_ why: String) -> String { String(localized: "没装上：\(why)") }

    static func needs(_ prerequisite: InstallPrerequisite) -> String {
        let version = "\(prerequisite.minimum.major).\(prerequisite.minimum.minor)"
        return String(localized: "需要 \(prerequisite.name) \(version) 以上")
    }

    static func of(_ kind: AgentKind, _ status: AgentStatus?, connected: Bool, touches: Bool) -> (StatusTone, Dotted?) {
        guard let status else { return (.calm, Dotted(String(localized: "检测中…"))) }
        guard touches else { return (.calm, Dotted(String(localized: "正式版在用，先用 \(kind.facts.homeVariable) 指定目录"))) }
        switch status.presence {
        case .tooOld(let version) where kind == .opencode: return (.notice, Dotted(String(localized: "需要 OpenCode 2，现在是 \(version.description)")))
        case .tooOld(let version): return (.notice, Dotted(String(localized: "\(version.description) 太旧，需要 \(kind.facts.minimumVersion.map(\.description) ?? "") 或更新")))
        case .unresponsive: return (.notice, Dotted(String(localized: "找到了，但问版本没有回应，稍后再看")))
        case .notFound: return (.calm, Dotted(String(localized: "没有检测到")))
        case .found(let version) where connected: return (.calm, Dotted(String(localized: "已接入"), version.map { "\(kind.name) \($0)" }))
        case .found: return (.calm, kind.readsAllSessions ? Dotted(String(localized: "读进它的会话记录")) : nil)
        }
    }
}

extension AgentKind {
    var readsAllSessions: Bool { self != .opencode && self != .dsh }
}

/// 一排圆钮：第一颗的左边与行区左边齐，一排满时最后一颗的右边与行区右边齐，中间等距；放不下时换行，后面各行用同一格距靠左。
/// 每颗按圆钮中线摆（名字可以比圆钮宽，以圆钮为中心向两边伸）。
private struct DiscRow: Layout {
    let disc: CGFloat
    let pitch: CGFloat
    let lineSpacing: CGFloat

    /// 一排几颗、相邻两颗中线隔多远：满排的那几颗从左边铺到右边。
    private func columns(_ width: CGFloat, count: Int) -> (Int, CGFloat) {
        let columns = min(max(1, Int((width - disc) / pitch) + 1), count)
        return (columns, columns > 1 ? (width - disc) / CGFloat(columns - 1) : 0)
    }

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (columns: Int, step: CGFloat, heights: [CGFloat]) {
        let (columns, step) = columns(width, count: subviews.count)
        let heights = stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)].map { $0.sizeThatFits(ProposedViewSize(width: pitch, height: nil)).height }.max() ?? 0
        }
        return (columns, step, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? CGFloat(subviews.count) * pitch
        let heights = rows(width, subviews).heights
        return CGSize(width: width, height: heights.reduce(0, +) + lineSpacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (columns, step, heights) = rows(bounds.width, subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                let center = bounds.minX + disc / 2 + CGFloat(column) * step
                subviews[index].place(at: CGPoint(x: center, y: y), anchor: .top, proposal: ProposedViewSize(width: pitch, height: nil))
            }
            y += height + lineSpacing
        }
    }
}
#endif
