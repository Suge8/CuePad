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
            HStack(spacing: Spacing.group) {
                source("AI 总结", sample: "原因找到了，正在跑测试", asks: true)
                source("Agent 原话", sample: "好，先看 redirect.ts 里跳转那段", asks: false)
            }
            .fixedSize(horizontal: false, vertical: true)
            .settingPicture()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("进展")
            SettingRow(title: "更新间隔") { interval(progress) }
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

    /// 卡上那句是它在进展里真会显示的样子，用同一种字
    private func source(_ title: LocalizedStringResource, sample: LocalizedStringResource, asks: Bool) -> some View {
        let chosen = services.settings.progress.asksModel == asks
        return ChoiceCard(chosen: chosen) { services.settings.progress.asksModel = asks } content: {
            VStack(alignment: .leading, spacing: Spacing.item) {
                Text(verbatim: String(localized: title)).font(Typography.meta).foregroundStyle(palette.ink2)
                Text(verbatim: String(localized: sample).textGlyphs).font(Typography.doing).foregroundStyle(chosen ? palette.ink : palette.ink2)
                    .lineLimit(2, reservesSpace: true)
            }
        }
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
#endif
