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

    static func trouble(_ transfer: FileTransfer?) -> String? {
        switch transfer {
        case .offline: String(localized: "离线")
        case .failed: String(localized: "下载失败")
        case .uploading, .downloading, nil: nil
        }
    }

    static func line(name: String, file: URL?, transfer: FileTransfer?) -> CueFileStatus {
        let kind = name.isEmpty ? nil : kind(of: name)
        let percent = { (fraction: Double) in fraction.formatted(.percent.precision(.fractionLength(0))) }
        return switch transfer {
        case .uploading(let fraction): CueFileStatus(detail: Dotted(kind, String(localized: "上传中 \(percent(fraction))")).visible, progress: fraction)
        case .downloading(0): CueFileStatus(detail: Dotted(kind, String(localized: "等待下载")).visible)
        case .downloading(let fraction): CueFileStatus(detail: Dotted(kind, String(localized: "下载中 \(percent(fraction))")).visible, progress: fraction)
        case .offline, .failed, nil: CueFileStatus(detail: Dotted(kind, trouble(transfer) ?? file.flatMap(size)).visible)
        }
    }
}
