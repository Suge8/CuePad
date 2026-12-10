#if os(macOS)
import AppKit
import CueBridge
import CueStore
import SwiftUI

struct SetupPanel: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.closePanel) private var close
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var checked = false
    @State private var skipped: Set<AgentKind> = []
    @State private var skipsCue = false
    @State private var working = false
    @State private var failures = SetupFailures()
    @State private var showsOthers = false

    private var agents: AgentIntegrations { services.agents }
    private var mac: MacAgents { workspace.localSetup }
    private var rows: [SetupRow] { workspace.setupRows(here: mac) }
    private var chosen: [AgentKind] { rows.filter { $0.step == .connect && !skipped.contains($0.kind) }.map(\.kind) }
    private var cueName: String { workspace.cue.name }
    private var setupCue: Workspace.SetupCue { workspace.setupCue(here: mac) }
    private var cueRowShown: Bool { setupCue == .enable || waiting != nil }
    private var waiting: String? { if case .waiting(let why) = setupCue { why } else { nil } }
    private var enablingCue: Bool { setupCue == .enable && !skipsCue }
    private var hasChoices: Bool { checked && (rows.contains { $0.step == .connect } || cueRowShown) }
    /// 还没有一家能用时，最靠前的那个能直接点的（登录、安装）是主钮
    private var lead: AgentKind? {
        guard setupCue == .needsAgent, !hasChoices else { return nil }
        return rows.first { row in
            switch row.step {
            case .install, .logIn, .loggingIn: true
            default: false
            }
        }?.kind
    }
    private var done: Bool { checked && rows.isEmpty && !cueRowShown }
    private var tidying: AgentLibrary? {
        guard done, let library = workspace.library, library.hostID == services.hostID, !library.automaticOrders.isEmpty else { return nil }
        return library
    }
    @State private var tidyingNow = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.part) {
            header
            // 不用 Form：浮层里的 Form 给开关报错位置、没有按下动作，读屏与辅助控制点不中（macOS 27 实测），行与设置页同一个（SettingRow）
            VStack(alignment: .leading, spacing: Spacing.group) { content }
                .font(Typography.body)
                .controlSize(.mini)
            footer
        }
        .padding(Spacing.part)
        .frame(width: 440)
        .animation(Motion.fade, value: checked)
        .onAppear { withAnimation(Motion.fading(Motion.nudge, reduceMotion: reduceMotion)) { shown = true } }
        .task {
            let activations = NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
            await workspace.recheckAgents()
            checked = true
            for await _ in activations { await workspace.recheckAgents() }
        }
    }

    private var header: some View {
        VStack(spacing: Spacing.item) {
            MascotArt(.hello).frame(width: 120, height: 120)
                .scaleEffect(shown || reduceMotion ? 1 : 0.9)
                .opacity(shown ? 1 : 0)
                .accessibilityHidden(true)
            Text(tidying != nil ? "把技能与规则收到一处" : setupCue == .none ? "接入 Agent" : "启用 \(cueName)")
                .font(Typography.heading).foregroundStyle(palette.ink)
            if tidying == nil, !done {
                Text(verbatim: setupCue == .none
                    ? AgentLine.connecting
                    : String(localized: "CuePad 不带模型：\(cueName) 和你的任务都借这台 Mac 上一家登录好的 Agent 来做。"))
                    .font(Typography.secondary).foregroundStyle(palette.ink2)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var content: some View {
        if !checked {
            note { Spinner(.small); Text("正在检测 Agent…") }
        } else {
            // 没装的退到折起的一组：已经装了的那家就是要找的，不和另外几家并排一样重；一家都没装时才都摊开
            let ready = rows.filter { $0.step.stage != .notInstalled }, others = rows.filter { $0.step.stage == .notInstalled }
            if !ready.isEmpty { group { ForEach(ready) { row($0) } } }
            if !others.isEmpty {
                if ready.isEmpty {
                    group { ForEach(others) { row($0) } }
                } else {
                    Fold(open: $showsOthers, press: .row) {
                        HStack(spacing: Spacing.item) {
                            Text("装别的 Agent").font(Typography.secondary).foregroundStyle(palette.ink2)
                            DisclosureChevron(open: showsOthers)
                        }
                        .padding(.horizontal, Spacing.tight).padding(.vertical, Spacing.item)
                    } content: {
                        if showsOthers { group { ForEach(others) { row($0) } } }
                    }
                }
            }
            if cueRowShown { group { cueRow } }
            if let tidying {
                SetupLibraryStep(library: tidying)
            } else if done {
                note { Text("都已接入") }
            }
        }
    }

    private func note(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: Spacing.item) { content() }.foregroundStyle(palette.ink2)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Spacing.tight)
    }

    private func row(_ row: SetupRow) -> some View {
        let kind = row.kind
        let (tone, line, busy) = describe(row)
        return SettingRow(title: .verbatim(kind.name), icon: kind.mark.image, tone: tone, busy: busy, status: line) {
            switch row.step {
            case .connect:
                check(kind.name, isOn: Binding(
                    get: { !skipped.contains(kind) },
                    set: { if $0 { skipped.remove(kind) } else { skipped.insert(kind) } }))
            case .install(let failure):
                action(failure == nil ? "安装" : "重试", kind) { await workspace.installAgent(kind) }
            case .needs(let prerequisite):
                Link("去官网", destination: prerequisite.site)
                    .buttonStyle(ControlButtonStyle(kind: .secondary))
                    .accessibilityLabel("\(prerequisite.name) 官网")
            case .logIn, .loggingIn:
                if let login = row.step.login(kind) {
                    action(login.action, kind) { await workspace.logIn(kind) }.help(login.help.map { Text(verbatim: String(localized: $0)) } ?? Text(verbatim: ""))
                }
            case .unusable:
                action("重试", kind) { await workspace.recheckAgents() }
            case .installing(let since, _):
                InstallClock(since: since)
            case .checking, .problem:
                EmptyView()
            }
        }
    }

    private func describe(_ row: SetupRow) -> (StatusTone, Dotted?, Bool) {
        let kind = row.kind
        switch row.step {
        case .connect:
            let (tone, line) = AgentLine.of(kind, agents.status(kind), connected: services.isConnected(kind), touches: agents.integration.touches(kind))
            return (tone, line, working && chosen.contains(kind))
        case .checking: return (.calm, Dotted(String(localized: "检查中…")), true)
        case .install(let failure?): return (.failure, Dotted(AgentLine.notInstalled(failure)), false)
        case .install: return (.calm, Dotted(String(localized: "运行官方安装脚本")), false)
        case .needs(let prerequisite): return (.notice, Dotted(AgentLine.needs(prerequisite)), false)
        case .installing(_, let line): return (.calm, Dotted(AgentLine.installing(line)), true)
        case .logIn, .loggingIn:
            let login = row.step.login(kind)
            return (login?.failed == true ? .failure : .calm, login?.line, login?.inProgress == true)
        case .unusable(let why), .problem(let why): return (.notice, Dotted(why), false)
        }
    }

    private func action(_ title: LocalizedStringResource, _ kind: AgentKind, _ run: @escaping () async -> Void) -> some View {
        Button(title) { Task { await run() } }
            .buttonStyle(ControlButtonStyle(kind: kind == lead ? .primary : .secondary))
            .accessibilityLabel("\(String(localized: title)) \(kind.name)")
    }

    private var cueRow: some View {
        let waiting = self.waiting
        let (tone, line): (StatusTone, Dotted?) = failures.cue.map { (.failure, Dotted($0)) }
            ?? (.calm, waiting.map { Dotted($0) } ?? Dotted(folder).nonEmpty)
        return SettingRow(
            title: "在这台 Mac 上启用", icon: Image(.cue), tone: tone, busy: waiting != nil || working && enablingCue, status: line
        ) {
            check(String(localized: "在这台 Mac 上启用 \(cueName)"), isOn: Binding(get: { waiting == nil && !skipsCue }, set: { skipsCue = !$0 }))
                .disabled(waiting != nil)
        }
    }

    private var folder: String? {
        guard let home = workspace.catalog?.project(Project.defaultID), workspace.catalog?.directories[home.id] == nil else { return nil }
        return String(localized: "任务在 \(workspace.pendingFolder(of: home)) 里做")
    }

    private func check(_ name: String, isOn: Binding<Bool>) -> some View {
        Toggle(name, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(working)
    }

    @ViewBuilder private var footer: some View {
        if let tidying {
            HStack(alignment: .center, spacing: Spacing.group) {
                Text(verbatim: String(localized: "做完能撤销；原来的那些进废纸篓")).font(Typography.meta).foregroundStyle(palette.ink3)
                Spacer(minLength: Spacing.item)
                Button("跳过") { close() }
                    .buttonStyle(ControlButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button {
                    tidyingNow = true
                    Task {
                        await workspace.tidy(tidying.automaticOrders, in: tidying)
                        close()
                    }
                } label: {
                    TidyLabel(title: "一键整理", working: tidyingNow)
                }
                .buttonStyle(ControlButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(tidyingNow)
            }
        } else if done {
            Button("完成") { close() }
                .buttonStyle(ControlButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if checked {
            HStack(spacing: Spacing.group) {
                Spacer(minLength: 0)
                Button("以后再说") { close() }
                    .buttonStyle(ControlButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                if hasChoices {
                    Button(primaryTitle) { setUp() }
                        .buttonStyle(ControlButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || chosen.isEmpty && !enablingCue)
                }
            }
        }
    }

    private var primaryTitle: LocalizedStringResource {
        if working { return enablingCue ? "启用中…" : "接入中…" }
        if chosen.isEmpty { return cueRowShown ? "启用" : "接入" }
        return enablingCue ? "接入并启用" : "接入"
    }

    private func setUp() {
        working = true
        let chosen = chosen, enablingCue = enablingCue
        Task {
            failures = await workspace.setUp(connecting: chosen, enablingCue: enablingCue)
            working = false
            if failures.isEmpty, tidying == nil { close() }
        }
    }

    private func group(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0) {
            Group(subviews: rows()) { subviews in
                ForEach(subviews) { row in
                    row.padding(.horizontal, Spacing.tight).padding(.vertical, Spacing.item)
                }
            }
        }
    }
}

#endif
