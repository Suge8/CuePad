import CueStore
import CueSync
import Observation
import os
import SwiftUI

@Observable
final class SyncChoices {
    private(set) var working = false
    private(set) var failure: String?

    struct Choice {
        let title: String
        let consequence: String
    }

    /// 两条路：把这台的传上去，或丢掉这台的、跟着云端（就地确认：`warning` 与确认钮 `confirm`）。换了账号与云端被清空（别的设备删除了全部数据、在 iCloud 设置里删了）说法不同。
    static func choices(for decision: SyncDecision) -> (upload: Choice, erase: Choice, warning: String, confirm: String) {
        switch decision {
        case .accountSwitched:
            (Choice(title: String(localized: "上传本机数据"), consequence: String(localized: "本机数据作为新内容传到当前账号")),
             Choice(title: String(localized: "用云端数据替换本机…"), consequence: String(localized: "丢弃本机的灵感、任务、项目与图片，从当前账号的云端重新下载")),
             String(localized: "本机的灵感、任务、项目与图片会被删除，无法撤销"), String(localized: "用云端数据替换本机"))
        case .cloudDataReset, .cloudDataDeleted:
            (Choice(title: String(localized: "把这台的数据传回去"), consequence: String(localized: "这台的灵感、任务、项目与附件重新传到 iCloud，别的设备会再收到")),
             Choice(title: String(localized: "跟着清空这台…"), consequence: String(localized: "这台的也删掉，与 iCloud 保持一致")),
             String(localized: "这台的灵感、任务、项目、附件与 Cue 的记忆会被删掉，删了找不回来"), String(localized: "清空这台"))
        }
    }
    static let keep = String(localized: "保留这一份")
    static let failed = String(localized: "没做成：这台设备的资料库读写出错，再试一次")

    func resolve(_ resolution: SyncResolution, _ services: AppServices) {
        run { try await services.resolveSync(resolution) }
    }

    func keep(_ choice: ConflictChoice, of conflict: CardConflict, _ services: AppServices) {
        let copy = conflict.copy.id
        run { try await services.store.resolveConflict(copy: copy, keep: choice) }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        failure = nil
        Task {
            defer { working = false }
            do { try await work() } catch {
                AppServices.log.error("同步的选择没做成：\(String(describing: error), privacy: .public)")
                failure = (error as? LibraryBusy)?.localizedDescription ?? Self.failed
            }
        }
    }
}

struct ConflictVersion: Identifiable {
    let label: String
    let card: Card
    let keep: ConflictChoice

    var id: String { label }
}

extension CardConflict {
    var versions: [ConflictVersion] {
        [ConflictVersion(label: String(localized: "现在的版本"), card: original, keep: .original), ConflictVersion(label: String(localized: "另一个版本"), card: copy, keep: .copy)]
    }
}
