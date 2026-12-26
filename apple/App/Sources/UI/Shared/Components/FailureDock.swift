import CueStore
import SwiftUI

struct FailureDock: View {
    let session: SessionState
    let delivery: DeliveryRequest?
    let catalog: AgentCatalog?
    let config: ConfigShown?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        let status = workspace.shownOnPage(session, delivery: delivery).status
        let failed: Failed? = switch status {
        case .failed, .interrupted: Failed(session: session, status: status)
        default: nil
        }
        DockedCard(failed) { callout($0) }
    }

    private struct Failed: Equatable {
        let session: SessionState
        let status: SessionShown.Status
    }

    @ViewBuilder private func callout(_ failed: Failed) -> some View {
        if failed.status == .interrupted {
            Callout(failed.status, text: String(localized: "Agent 的进程中途退出了，这一轮没做完。说一句，它接着做"), docked: true)
        } else {
            failure(failed)
        }
    }

    @ViewBuilder private func failure(_ failed: Failed) -> some View {
        let session = failed.session, status = failed.status
        let text = session.detail ?? String(localized: "Mac 没有说明原因")
        let rescue = SessionRescue.of(session)
        if case .usage(let url) = rescue {
            Callout(status, text: text, docked: true) {
                ActionRow {
                    Link("管理用量", destination: url).buttonStyle(ControlButtonStyle(kind: .primary))
                    handOver(session)
                }
            }
        } else if rescue == .retry {
            Callout(status, text: text, docked: true) {
                Button { workspace.retry(session) } label: { Label("重试", icon: .retry) }
                    .buttonStyle(ControlButtonStyle(kind: .secondary))
            }
        } else if let menu = modelMenu(session) {
            Callout(status, text: text, docked: true) {
                ActionRow {
                    MenuButton(sections: menu.sections(quotas: services.accountQuotas.items, at: .now), accessibilityLabel: "换个模型") {
                        Text("换个模型").modifier(ControlSurface(kind: .secondary))
                    }
                    handOver(session)
                }
            }
        } else {
            Callout(status, text: text, docked: true)
        }
    }

    /// 额度用完了：同一家换模型多半也用不了，交给新会话换一家接着做。叫来帮忙的不给：任务在叫它的那条手里，交出去会把它拿走。
    @ViewBuilder private func handOver(_ session: SessionState) -> some View {
        if session.failure?.known == .quota, session.calledBy == nil {
            Button("交给新会话") { workspace.handOver(session) }.buttonStyle(ControlButtonStyle(kind: .secondary))
        }
    }

    private func modelMenu(_ session: SessionState) -> ModelMenu? {
        guard [.quota, .login].contains(session.failure?.known), let config,
              let models = catalog?.models, !models.isEmpty else { return nil }
        return .session(SessionAddress(session), models: models, current: config.model?.key, in: workspace)
    }
}
