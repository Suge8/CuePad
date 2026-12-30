#if os(macOS)
import CueStore
import SwiftUI

/// 在跑的卡上那一句怎么来、多久换一次（`ProgressPreference`）。
struct ProgressRows: View {
    static let group = "progress"
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var mac: MacAgents?

    var body: some View {
        let progress = services.settings.progress
        let writers = (mac?.agents ?? []).filter { AgentCapabilities.of($0.kind, model: nil).contains(.lines) && !$0.models.isEmpty }
        Group {
            VStack(alignment: .leading, spacing: Spacing.group) {
                Text("进行中的任务卡上写什么").font(Typography.secondary).foregroundStyle(palette.ink2)
                HStack(alignment: .top, spacing: Spacing.group) {
                    LineChoice(title: "AI 总结", line: "原因找到了，正在跑测试", chosen: progress.asksModel) { services.settings.progress.asksModel = true }
                    LineChoice(title: "Agent 原话", line: "好，我先看 redirect.ts 里跳转那段", chosen: !progress.asksModel) { services.settings.progress.asksModel = false }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, Spacing.tight)
            if progress.asksModel { SettingRow(title: "更新间隔") { interval(progress) } }
            if progress.asksModel, !writers.isEmpty {
                ForEach(writers) { agent in
                    let title: LocalizedStringResource = writers.count > 1 ? "\(agent.kind.name) 的模型" : "模型"
                    SettingRow(title: title) { model(agent, progress, title: title) }
                }
                SettingRow(title: "思考强度") { effort(progress) }
            }
        }
        .observing(services.store, into: $mac, onError: workspace.fail) { [host = services.hostID] in try $0.macAgents(on: host) }
    }

    private func interval(_ progress: ProgressPreference) -> some View {
        let name = { (minutes: Int) in String(localized: "\(minutes) 分钟") }
        return MenuButton(sections: [ChoiceMenu.Section(choices: ProgressPreference.intervals.map { minutes in
            ChoiceMenu.Choice(title: .verbatim(name(minutes)), checked: minutes == progress.minutes) { services.settings.progress.minutes = minutes }
        })], accessibilityLabel: "更新间隔", value: name(progress.minutes)) { SettingPick(value: name(progress.minutes)) }
    }

    private func effort(_ progress: ProgressPreference) -> some View {
        MenuButton(sections: [ChoiceMenu.Section(choices: ProgressPreference.efforts.map { level in
            ChoiceMenu.Choice(title: .verbatim(level.label), checked: level == progress.thinking) { services.settings.progress.thinking = level }
        })], accessibilityLabel: "思考强度", value: progress.thinking.label) { SettingPick(value: progress.thinking.label) }
    }

    /// 点过的那个已经不在这家的清单里时照“自动”写：写的那一头也是这样退回去的（`LineWriter`）
    private func model(_ agent: MacAgent, _ progress: ProgressPreference, title: LocalizedStringResource) -> some View {
        let current = progress.models[agent.kind].flatMap { key in agent.models.first { $0.key == key } }
        let shown = current?.displayName ?? String(localized: "自动", table: "Menu")
        let auto = ChoiceMenu.Section(choices: [
            ChoiceMenu.Choice(title: LocalizedStringResource("自动", table: "Menu"), subtitle: LocalizedStringResource("同一家里便宜的", table: "Menu"), checked: current == nil) { services.settings.progress.models[agent.kind] = nil }
        ])
        let models = ModelMenu(models: agent.models, current: current?.key, host: services.hostID, agent: agent.kind) {
            services.settings.progress.models[agent.kind] = $0.key
        }
        return MenuButton(sections: [auto] + models.sections(quotas: services.accountQuotas.items, at: .now), accessibilityLabel: title, value: shown) { SettingPick(value: shown) }
    }
}

/// 一张缩小的进行中的卡（`BoardTaskCard`）：两张只差中间那一句，名字写在卡下面，同「外观」那三张。
private struct LineChoice: View {
    let title: LocalizedStringResource
    let line: LocalizedStringResource
    let chosen: Bool
    let choose: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: choose) {
            VStack(spacing: Spacing.glyph) {
                card.overlay {
                    RoundedRectangle(cornerRadius: Radius.card).strokeBorder(chosen ? palette.ink : palette.hair, lineWidth: chosen ? 2 : 1)
                }
                Text(verbatim: String(localized: title)).font(chosen ? Typography.metaBold : Typography.meta).foregroundStyle(chosen ? palette.ink : palette.ink3)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(line))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                AgentGrain(agent: .known(.pi), shown: SessionShown(status: .working(.thinking)))
                Text("修复登录页白屏").font(Typography.doingName).foregroundStyle(palette.ink2).lineLimit(1)
            }
            Text(verbatim: String(localized: line).textGlyphs).font(Typography.doing).foregroundStyle(palette.ink)
                .lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxHeight: .infinity, alignment: .top)
            HStack {
                Text("个人网站")
                Spacer(minLength: Spacing.item)
                Text("12 分钟")
            }
            .font(TaskMetrics.caption).foregroundStyle(palette.ink3).lineLimit(1)
        }
        .padding(.vertical, BoardCardMetrics.pad)
        .boardCard()
    }
}
#endif
