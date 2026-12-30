import CueStore
import SwiftUI

struct AttachmentRetentionRow: View {
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @State private var retention: AttachmentRetention?

    var body: some View {
        SettingRow(title: "清理发过的附件", status: retention == .forever ? nil : Dotted(String(localized: "灵感和任务里的一直保留"))) {
            if let retention {
                MenuButton(sections: [choices(retention)], accessibilityLabel: "清理发过的附件", value: retention.name) { SettingPick(value: retention.name) }
            }
        }
        .observing(services.store, into: $retention, onError: workspace.fail) { try $0.attachmentRetention() }
    }

    private func choices(_ current: AttachmentRetention) -> ChoiceMenu.Section {
        ChoiceMenu.Section(choices: AttachmentRetention.allCases.map { choice in
            ChoiceMenu.Choice(title: .verbatim(choice.name), checked: choice == current) { choose(choice) }
        })
    }

    private func choose(_ choice: AttachmentRetention) {
        retention = choice
        workspace.attempt { [store = services.store] in try await store.setAttachmentRetention(choice) }
    }
}

private extension AttachmentRetention {
    var name: String {
        switch self {
        case .week, .month, .quarter: String(localized: "\(rawValue) 天后")
        case .year: String(localized: "1 年后")
        case .forever: String(localized: "从不")
        }
    }
}
