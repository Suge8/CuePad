import CueStore
import SwiftUI

extension View {
    func refreshesQuota(open: Bool) -> some View { modifier(QuotaRefreshOnAppear(open: open)) }
}

private struct QuotaRefreshOnAppear: ViewModifier {
    let open: Bool
    @Environment(AppServices.self) private var services
    @Environment(\.pageActive) private var active
    @State private var openings = 0
    #if os(iOS)
    // 手机回到前台再看一次；Mac 的窗口由 AppKit 托管，没有 SwiftUI 场景，场景阶段一直不是 active，只看页在不在前台
    @Environment(\.scenePhase) private var phase
    private var foreground: Bool { phase == .active }
    #else
    private var foreground: Bool { true }
    #endif

    private struct Run: Equatable {
        let key: [String]
        let openings: Int
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: open) { _, open in if open { openings += 1 } }
            .task(id: active && foreground ? Run(key: services.quotaRefreshKey, openings: openings) : nil) {
                guard active && foreground else { return }
                await services.refreshQuota(.automatic)
            }
    }
}

struct QuotaRefreshNote: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        switch services.accountQuotas.phase {
        case .idle, .running(_, _, after: nil): EmptyView()
        case .running(_, _, after: let reason?): line(reason, retrying: true)
        case .failed(let reason, _, _): line(reason, retrying: false)
        }
    }

    private func line(_ reason: ShownText, retrying: Bool) -> some View {
        HStack(spacing: Spacing.item) {
            // 原因另起一行、不接在冒号后面：中文一句折行时，系统把头一行的字距撑开排满
            VStack(alignment: .leading, spacing: 0) {
                Text("没能查到最新额度").font(Typography.metaBold).foregroundStyle(palette.failure)
                Text(verbatim: reason.text).font(Typography.meta).foregroundStyle(palette.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Group {
                if retrying {
                    Text("正在查询").font(Typography.meta).foregroundStyle(palette.ink3)
                } else {
                    Button("重试") { Task { await services.refreshQuota(.manual) } }
                        .buttonStyle(ControlButtonStyle(size: .compact))
                        .accessibilityHint("再查一次额度")
                }
            }
            .fixedSize()
        }
    }
}
