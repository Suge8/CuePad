import CueEditor
import CueStore
import CueSync
import CueText
import Foundation

nonisolated enum FileStatus {
    private static func kind(of name: String) -> String {
        PreviewKind(fileName: name)?.label ?? AttachmentKey.format(ofName: name).uppercased().nonEmpty ?? String(localized: "文件")
    }

    static var overQuota: String { String(localized: "iCloud 空间已满：附件暂存本机，腾出空间后继续上传") }

    private static func size(of file: URL) -> String? {
        guard let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return bytes.formatted(.byteCount(style: .file))
    }

    @MainActor static func trouble(_ key: String, _ syncing: SyncDriver) -> String? {
        switch (syncing.fileTransfers[key], syncing.fileWait) {
        case (.waiting, .offline): String(localized: "无法连接")
        case (.waiting, .notSyncing): String(localized: "未在同步")
        case (.failed(.cleaned), _): String(localized: "已清理")
        case (.failed, _): String(localized: "下载失败")
        case (.waiting, .turn), (.uploading, _), (.downloading, _), (nil, _): nil
        }
    }

    @MainActor static func line(name: String, file: URL?, key: String, _ syncing: SyncDriver) -> CueFileStatus {
        let kind = name.isEmpty ? nil : kind(of: name)
        let percent = { (fraction: Double) in fraction.formatted(.percent.precision(.fractionLength(0))) }
        return switch syncing.fileTransfers[key] {
        case .uploading(let fraction): CueFileStatus(detail: Dotted(kind, String(localized: "上传中 \(percent(fraction))")).visible, progress: fraction)
        case .downloading(let fraction): CueFileStatus(detail: Dotted(kind, String(localized: "下载中 \(percent(fraction))")).visible, progress: fraction)
        case .waiting: CueFileStatus(detail: Dotted(kind, trouble(key, syncing) ?? String(localized: "等待下载")).visible)
        case .failed, nil: CueFileStatus(detail: Dotted(kind, trouble(key, syncing) ?? file.flatMap(size)).visible)
        }
    }
}
