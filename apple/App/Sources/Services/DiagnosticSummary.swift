import Foundation
import MachO

nonisolated enum DiagnosticSummary {
    static let shownTimes = 5
    static let shownReasons = 3

    static func text(_ reports: [CrashReport]) -> String {
        let groups = Dictionary(grouping: reports, by: signature).values.sorted { $0[0].date > $1[0].date }
        let head = String(localized: "CuePad 诊断摘要：\(reports.count) 份，\(groups.count) 种")
        return ([head] + groups.map(block)).joined(separator: "\n\n")
    }

    private static func signature(_ report: CrashReport) -> String {
        [report.kind.rawValue, report.exception ?? "", report.signal ?? "", report.cause, report.trail.first ?? ""]
            .joined(separator: "|") + report.frames.map(\.text).joined(separator: "|") + report.samples.map { $0.frames.map(\.text).joined(separator: "|") }.joined(separator: "||")
    }

    private static func block(_ group: [CrashReport]) -> String {
        let report = group[0]
        var lines = [group.count > 1 ? "\(report.title) × \(group.count)" : report.title]
        let times = group.prefix(shownTimes).map(\.shownDate).formatted(.list(type: .and)) + (group.count > shownTimes ? "…" : "")
        lines.append(String(localized: "时间：\(times)"))
        let versions = Set(group.compactMap(\.app?.visible)).sorted()
        if !versions.isEmpty { lines.append(String(localized: "版本：\(versions.formatted(.list(type: .and)))")) }
        if let explanation = report.explanation { lines.append(String(localized: "说明：\(explanation)")) }
        var seen = Set<String>()
        let reasons = group.compactMap { $0.reason?.replacing("\n", with: " ") }.filter { seen.insert($0).inserted }
        lines += reasons.prefix(shownReasons).map { String(localized: "原因：\($0)") }
        if reasons.count > shownReasons { lines.append("…") }
        lines += report.trail.map { "  \($0)" }
        if !report.frames.isEmpty {
            lines.append(report.framesTitle)
            lines += report.frames.map { "  \($0.text)" }
        }
        if !report.samples.isEmpty {
            lines.append(String(localized: "主线程取样（CuePad 自己的帧）："))
            for sample in report.samples {
                lines.append("  \(sample.title)")
                lines += sample.frames.isEmpty ? ["    " + String(localized: "（没有 CuePad 的帧）")] : sample.frames.map { "    \($0.place)" }
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// 这台设备此刻载入的二进制，按 UUID 认（MetricKit 的帧有的不带二进制名）：系统库在同一个系统版本上 UUID 不变，
/// 所以在出事的那台设备上导出时认得出；CuePad 的二进制只认得出这一个构建的。主线程卡住的取样按地址落在哪个的 __TEXT 里认（`all()`）。
nonisolated enum LoadedImages {
    struct Image: Sendable {
        let name: String
        let uuid: String
        let own: Bool
        let start: UInt
        let end: UInt
    }

    private static let byUUID: [String: Image] = Dictionary(all().map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

    static func frame(name: String?, uuid: String?, offset: Int?, address: Int?) -> CrashReport.Frame {
        let uuid = uuid?.uppercased()
        let image = uuid.flatMap { byUUID[$0] }
        let binary = name ?? image?.name ?? uuid.map { String($0.prefix(8)) } ?? "?"
        return CrashReport.Frame(binary: binary, offset: offset, own: image?.own ?? (binary == executable), uuid: uuid, address: address)
    }

    private static let executable = Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String

    static func all() -> [Image] {
        let bundle = Bundle.main.bundlePath
        var images: [Image] = []
        for index in 0..<_dyld_image_count() {
            guard let header = _dyld_get_image_header(index), let path = _dyld_get_image_name(index).map(String.init(cString:)),
                  let (uuid, text) = commands(of: header)
            else { continue }
            let start = UInt(bitPattern: header)
            images.append(Image(name: URL(filePath: path).lastPathComponent, uuid: uuid, own: path.hasPrefix(bundle), start: start, end: start + text))
        }
        return images
    }

    /// UUID 与 __TEXT 段的大小（镜像头就在 __TEXT 开头）。
    private static func commands(of header: UnsafePointer<mach_header>) -> (uuid: String, text: UInt)? {
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        var uuid: String?, text: UInt?
        for _ in 0..<header.pointee.ncmds {
            let load = command.load(as: load_command.self)
            if load.cmd == LC_UUID { uuid = UUID(uuid: command.load(as: uuid_command.self).uuid).uuidString }
            if load.cmd == LC_SEGMENT_64 {
                let segment = command.load(as: segment_command_64.self)
                if withUnsafeBytes(of: segment.segname, { $0.starts(with: "__TEXT\0".utf8) }) { text = UInt(segment.vmsize) }
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return uuid.flatMap { uuid in text.map { (uuid, $0) } }
    }
}
