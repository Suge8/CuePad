#if os(macOS)
import CueBridge
import CueStore
import SwiftUI

/// 各家 Agent 一排圆钮：接入的实心墨底反白图形，没接入的淡底灰图形，名字在下；点一下接入或断开。
/// 要装、要升级、缺前置、要登录的，圆钮右上角一颗琥珀点，点圆钮从它长出气泡（接入了也是出气泡，不断开），里面是现状与安装、升级、去官网或登录；
/// 没装上、登录失败的是红点。要不要登录与接入面板读同一份（`Workspace.setupStep`）。安装中、登录中圆钮里转圈（这时不用墨底：转圈是墨色）。
/// 那句原因只进气泡、悬停提示与读屏，不进排版：名字区固定两行高，一排的高度不随状态变。
/// 说明合成组标题旁的一个问号（`Help`）。名字居中在各自圆钮下，可以比圆钮宽；怎么排见 `DiscRow`。
struct AgentDock: View {
    var body: some View {
        DiscRow(gap: Spacing.item, lineSpacing: Spacing.group) {
            ForEach(AgentKind.allCases) { AgentTile(kind: $0) }
        }
        // 宽处组标题按首行基线对齐；这一组没有字在顶上，让标题对着圆钮的中线
        .alignmentGuide(.firstTextBaseline) { $0[.top] + AgentTile.titleLine }
    }

    struct Help: View {
        var body: some View {
            SettingBubble(title: .verbatim("Agent"), width: 400) {
                Text(verbatim: AgentLine.connecting)
                Text("不接入也能让 CuePad 在后台开会话。")
                Text(verbatim: String(localized: "CuePad 开的会话都知道用 cuepad 把页面、文档和截图发到你手机上看。"))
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
            self == .opencode ? String(localized: "会话直连 OpenCode 的后台服务，不用另装。") : nil,
        ].compactMap { $0 }
    }
}

private struct AgentTile: View {
    let kind: AgentKind
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var outcome: Outcome?
    @State private var setup = BubbleSwitch()

    private enum Outcome: Equatable {
        case failed(String)
    }

    nonisolated static let disc: CGFloat = 48
    /// 组标题的基线落在圆钮中线稍下，看着与圆钮居中。
    nonisolated static var titleLine: CGFloat { Spacing.tight + disc / 2 + Spacing.glyph }

    var body: some View {
        let status = services.agents.status(kind)
        let connected = services.isConnected(kind)
        let login = workspace.setupStep(kind, here: workspace.localSetup)?.login(kind)
        let needsSetup = status.map(Self.needsSetup) == true && !installing
        let (tone, line) = describe(status, login: login)
        let dot: Color? = line == nil ? nil : tone == .failure ? palette.failure : needsSetup || tone == .notice ? palette.waiting : nil
        let reason = dot != nil || (tone == .calm && !connected && !needsSetup) ? line : nil
        let opensBubble = needsSetup || installing || login != nil
        let busy = installing || login?.inProgress == true
        let enabled = opensBubble || status.map(canToggle) == true
        Button {
            if opensBubble { setup.toggle() } else { apply(!connected) }
        } label: {
            VStack(spacing: Spacing.tight) {
                ZStack {
                    Circle().fill(connected && !busy ? palette.ink : palette.fill)
                    if busy {
                        Spinner(.small)
                    } else {
                        kind.mark.image.font(Glyph.large).foregroundStyle(connected ? palette.desk : palette.ink3)
                    }
                }
                .frame(width: Self.disc, height: Self.disc)
                .modifier(DiscHover())
                .cornerDot(round: true) {
                    if let dot { StatusDot(color: dot, rim: palette.desk).transition(.opacity) }
                }
                NameBox {
                    Text(verbatim: kind.name).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
                    ForEach(kind.name.split(separator: " "), id: \.self) { Text(verbatim: String($0)).hidden() }
                }
                .font(Typography.metaBold).foregroundStyle(connected ? palette.ink : palette.ink3)
            }
            .padding(.vertical, Spacing.tight)
            .opacity(enabled ? 1 : ControlMetrics.disabledOpacity)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.mark))
        .disabled(!enabled)
        .help(reason.map { Text($0) } ?? Text(verbatim: ""))
        .bubble($setup) { setupBubble(status, line: line, login: login) }
        .onChange(of: opensBubble) { _, opens in if !opens { setup.open = false } }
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

    @ViewBuilder private func setupBubble(
        _ status: AgentStatus?, line: Dotted?, login: SetupLogin?
    ) -> some View {
        SettingBubble(title: .verbatim(kind.name), width: 320) {
            if let line { Text(line) }
            if let login {
                Button(login.action) { Task { await workspace.logIn(kind) } }.settingAction()
            } else if let installingSince {
                InstallClock(since: installingSince)
            } else if let status {
                if let prerequisite = status.lacking {
                    Link("去官网", destination: prerequisite.site).settingAction().accessibilityLabel("\(prerequisite.name) 官网")
                } else {
                    Button(kind.facts.upgrades(status.presence) ? "升级" : "安装") { install() }
                    .settingAction()
                    Text(verbatim: String(localized: "安装、升级在后台运行官方命令：\(kind.facts.installCommand(status.presence))"))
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

    private var installingSince: Date? { if case .installing(let since, _) = services.agents.jobs[kind] { since } else { nil } }
    private var installing: Bool { installingSince != nil }

    private func describe(
        _ status: AgentStatus?, login: SetupLogin?
    ) -> (StatusTone, Dotted?) {
        if case .failed(let message) = outcome { return (.failure, Dotted(message)) }
        if case .installing(_, let stage) = services.agents.jobs[kind] { return (.calm, stage.map { Dotted(AgentLine.installing($0)) }) }
        if let login {
            if login.failed { return (.failure, login.line) }
            if login.inProgress { return (.calm, login.line) }
            return (.notice, login.line ?? Dotted(MacAgentProblem.Reason.notLoggedIn.description))
        }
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

enum AgentLine {
    /// 接入是做什么的：设置页的问号气泡与接入面板的副标题同一句
    static var connecting: String {
        String(localized: "接入后，这台 Mac 上的会话记录都能在 CuePad 里翻看，终端里开的也在；对其中一个发话，CuePad 在后台接着它。")
    }

    static func installing(_ stage: InstallStage) -> String {
        switch stage {
        case .downloading: String(localized: "正在下载")
        case .verifying: String(localized: "正在校验")
        case .unpacking: String(localized: "正在解包")
        case .installing: String(localized: "正在安装")
        }
    }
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

/// 悬停底只围着圆钮一圈，七颗一样大
private struct DiscHover: ViewModifier {
    @Environment(\.buttonHovered) private var lit
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.overlay {
            if lit { Circle().fill(palette.fill).padding(-Spacing.tight).allowsHitTesting(false).transition(.opacity) }
        }
    }
}

/// 名字（第一个子视图）按词折、在给的宽里居中：宽至少是最长那个词（其后几个隐藏的子视图量出来），给得再宽也只到一行排得下为止
private struct NameBox: Layout {
    private func width(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGFloat {
        let longest = subviews.dropFirst().map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let whole = subviews[0].sizeThatFits(.unspecified).width
        return max(longest, min(proposal.width ?? whole, whole))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(proposal, subviews)
        return CGSize(width: width, height: subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// 一排圆钮，每颗至少占圆钮与名字里最长那个词宽的那个（给它零宽时量出的宽）、以圆钮中线居中：
/// 满排时第一颗占位的左缘与最后一颗的右缘顶到行区两端，中线等距；相邻两颗的占位隔不出 `gap` 就换行，各行均分（七颗是 4 + 3，不是 6 + 1），
/// 各行用同一组中线、靠左。相邻两颗之间多出的空对半分给两边的名字（放得下就不折），首末两颗不往行区外伸。
private struct DiscRow: Layout {
    let gap: CGFloat
    let lineSpacing: CGFloat

    private struct Grid {
        let columns: Int
        let centers: [CGFloat]
        /// 每列的名字最宽给到多少
        let widths: [CGFloat]
    }

    private func grid(_ width: CGFloat, _ least: [CGFloat]) -> Grid {
        var fits = least.count
        while true {
            let rows = (least.count + fits - 1) / fits
            let columns = (least.count + rows - 1) / rows
            let halves = (0..<columns).map { column in stride(from: column, to: least.count, by: columns).map { least[$0] / 2 }.max() ?? 0 }
            let step = columns > 1 ? (width - halves[0] - halves[columns - 1]) / CGFloat(columns - 1) : 0
            let spare = zip(halves, halves.dropFirst()).map { step - gap - $0 - $1 }
            if columns == 1 || spare.allSatisfy({ $0 >= 0 }) {
                let widths = halves.indices.map { column in
                    column == 0 || column == columns - 1 ? 2 * halves[column] : 2 * halves[column] + min(spare[column - 1], spare[column])
                }
                return Grid(columns: columns, centers: (0..<columns).map { halves[0] + CGFloat($0) * step }, widths: widths)
            }
            fits = columns - 1
        }
    }

    private func layout(_ width: CGFloat, _ subviews: Subviews) -> (grid: Grid, heights: [CGFloat]) {
        let grid = grid(width, subviews.map { $0.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width })
        let heights = stride(from: 0, to: subviews.count, by: grid.columns).map { start in
            (start..<min(start + grid.columns, subviews.count)).map {
                subviews[$0].sizeThatFits(ProposedViewSize(width: grid.widths[$0 - start], height: nil)).height
            }.max() ?? 0
        }
        return (grid, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + gap * CGFloat(max(subviews.count - 1, 0))
        let heights = layout(width, subviews).heights
        return CGSize(width: width, height: heights.reduce(0, +) + lineSpacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (grid, heights) = layout(bounds.width, subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            for column in 0..<grid.columns {
                let index = row * grid.columns + column
                guard index < subviews.count else { break }
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + grid.centers[column], y: y), anchor: .top, proposal: ProposedViewSize(width: grid.widths[column], height: nil))
            }
            y += height + lineSpacing
        }
    }
}
#endif
