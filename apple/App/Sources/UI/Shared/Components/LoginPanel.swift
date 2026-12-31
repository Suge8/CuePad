import CueStore
import SwiftUI

/// 在手机、iPad 或另一台 Mac 上重新登录那台 Mac 上的一家：登录页由那台 Mac 给（`LoginRequest`），在这里打开。
/// 要带码回去的（Claude）登完贴一下，自己知道登没登完的（Codex、Grok）登好就收；在别处登不了的，那台 Mac 上已经打开了登录的地方。
struct LoginPanel: View {
    let ask: LoginAsk
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.closePanel) private var close
    @Environment(\.openURL) private var openURL
    @State private var step = Step.asking
    @State private var opened = false

    private enum Step: Equatable {
        case asking, page(LoginPage), entering, onMac, failed(String)
    }

    var body: some View {
        VStack(spacing: Spacing.part) {
            VStack(spacing: Spacing.group) {
                AgentGrain(agent: Open(rawValue: ask.source.agent), shown: SessionShown(status: .asking), side: Self.mark)
                Text(verbatim: Fault(.login, at: ask.source).request).font(Typography.heading).foregroundStyle(palette.ink)
                if let code {
                    Text(verbatim: code).font(Typography.quotaNumber).monospaced().foregroundStyle(palette.ink).alwaysSelectable()
                }
                if let line {
                    Text(verbatim: line).font(Typography.secondary).foregroundStyle(palette.ink2).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).transition(.opacity)
                }
            }
            ActionRow { actions }
        }
        .padding(Spacing.part)
        .frame(maxWidth: .infinity)
        .animation(Motion.fade, value: step)
        .animation(Motion.fade, value: opened)
        #if os(iOS)
        .presentationDetents([.height(Self.height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(palette.paper)
        #else
        .frame(width: 360)
        #endif
        .task { await request() }
        .onChange(of: broken) { if !broken { finish() } }
    }

    /// 那一处还断着。登好了那台 Mac 自己接上，这里跟着收
    private var broken: Bool {
        workspace.lineup.board.outages.contains { $0.id.kind == .login && $0.id.host == ask.host && $0.fault.source == ask.source }
    }

    private var code: String? {
        if case .page(let page) = step, case .shown(let code) = page.code { code } else { nil }
    }

    private var line: String? {
        switch step {
        case .page(let page) where opened: page.code == .returned ? String(localized: "登录后拷贝网页上的登录码，回来粘贴") : String(localized: "登录后自动继续")
        case .onMac: String(localized: "已在 Mac 上打开，在那里登录")
        case .failed(let why): why
        case .asking, .page, .entering: nil
        }
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case .asking, .entering:
            Button(step == .asking ? "打开登录页" : "正在登录…") {}.buttonStyle(ControlButtonStyle(kind: .primary)).disabled(true)
        case .page(let page):
            if opened, page.code == .returned {
                Button("重新打开") { open(page) }.buttonStyle(ControlButtonStyle(kind: .secondary))
                PasteButton(payloadType: String.self) { if let code = $0.first { enter(code) } }
                    .labelStyle(.titleOnly).buttonBorderShape(.capsule).controlSize(.large).tint(palette.action)
            } else if let code, !page.url.absoluteString.contains(code) {
                Button("拷贝并打开登录页") {
                    workspace.copy(code, says: false)
                    open(page)
                }
                .buttonStyle(ControlButtonStyle(kind: opened ? .secondary : .primary))
            } else {
                Button("打开登录页") { open(page) }.buttonStyle(ControlButtonStyle(kind: opened ? .secondary : .primary))
            }
        case .onMac:
            #if os(iOS)
            Button("在 Mac 上操作") { Task { await workspace.operate(on: ask.host) } }.buttonStyle(ControlButtonStyle(kind: .primary))
            #endif
        case .failed:
            Button("重试") { Task { await request() } }.buttonStyle(ControlButtonStyle(kind: .primary))
        }
    }

    private func open(_ page: LoginPage) {
        openURL(page.url)
        opened = true
    }

    private func request() async {
        (step, opened) = (.asking, false)
        do {
            step = try await workspace.services.requestLogin(ask.source, on: ask.host).map(Step.page) ?? .onMac
        } catch is CancellationError {
        } catch { step = .failed(error.localizedDescription) }
    }

    private func enter(_ code: String) {
        step = .entering
        Task {
            do {
                _ = try await workspace.services.requestLogin(ask.source, code: code, on: ask.host)
                finish()
            } catch { step = .failed(error.localizedDescription) }
        }
    }

    private func finish() {
        guard workspace.login?.id == ask.id else { return }
        workspace.say("已登录 \(ask.source.name)")
        close()
    }

    private static let mark: CGFloat = 44
    private static let height: CGFloat = 300
}
