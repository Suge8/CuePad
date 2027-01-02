import CueStore
import MetricKit
import Observation
import os

/// MetricKit 的诊断一般在下次启动或隔天才交来。存本机（`DiagnosticArchive`），连着 iCloud 时经你自己的私有库送到你的 Mac（`DiagnosticOutbox`），
/// Mac 落成文件给 agent 读（`DiagnosticInbox`）；不经别人。手机与 Mac 都不在手边、要发给别人时用设置页"导出诊断"。
@Observable
final class Diagnostics {
    private(set) var reports: [CrashReport]
    #if os(iOS)
    private(set) var canSend = false
    #endif
    @ObservationIgnored let archive: DiagnosticArchive
    @ObservationIgnored private let activity: ActivityDiagnosticRecorder
    @ObservationIgnored private var subscriber: Subscriber?
    @ObservationIgnored private var outbox: DiagnosticOutbox?
    private static let log = Logger(subsystem: AppIdentity.id, category: "diagnostics")

    var latest: CrashReport? { reports.first }

    init(directory: URL) {
        archive = DiagnosticArchive(directory: directory)
        activity = ActivityDiagnosticRecorder(archive: archive)
        archive.tidy()
        reports = archive.reports()
    }

    /// 幂等。`metricKit` 只在用户的设备上（`touchesRealWorld`）才订阅，并取一次系统已经攒着的（订阅之前到的）。
    /// `downloads`：那几天从 iCloud 下载了多少，并进系统交来的每日用量：系统只给一个总数，说不出是哪类记录、哪些是附件原件。
    /// `outbox` 在连着 iCloud 时给：存档一变就对一遍云上的，这里先对一遍（之前没送成的，账号认好才发）。
    func start(metricKit: Bool, outbox: DiagnosticOutbox?, downloads: @escaping @Sendable (_ from: Date, _ to: Date) async throws -> Downloads) {
        if self.outbox == nil, let outbox {
            self.outbox = outbox
            #if os(iOS)
            canSend = true
            #endif
            push()
        }
        guard metricKit, subscriber == nil else { return }
        let subscriber = Subscriber(
            handler: { [weak self] payloads in Task { @MainActor in self?.record(payloads) } },
            usage: { [weak self] days in Task { @MainActor in self?.record(usage: days, downloads) } })
        MXMetricManager.shared.add(subscriber)
        self.subscriber = subscriber
        record(MXMetricManager.shared.pastDiagnosticPayloads.map { $0.jsonRepresentation() })
        record(usage: MXMetricManager.shared.pastPayloads.map(Usage.init), downloads)
    }

    /// 看着主线程卡没卡（`MainThreadWatch`，整个进程一份、只报给最后开它的）。只在 App 启动时开：测试里几百条用例共用一个主线程，
    /// 谁开了，别的用例挤出来的卡住就都记进谁的存档。
    func watchMainThread() {
        MainThreadWatch.shared.start(archive: archive, version: AppServices.version) { [weak self] note in self?.recorded(note) }
    }

    func record(_ payloads: [Data]) {
        for payload in payloads {
            do { try archive.store(payload) } catch { AppServices.log.error("诊断存档失败：\(String(describing: error))") }
        }
        reload()
    }

    private func record(usage days: [Usage], _ downloads: @escaping @Sendable (Date, Date) async throws -> Downloads) {
        guard !days.isEmpty else { return }
        Task {
            for day in days {
                var usage = day.json
                do { usage = try day.adding(try await downloads(day.start, day.end)) } catch { AppServices.log.error("下载计数没并进用量：\(String(describing: error))") }
                do { try archive.store(usage: usage, until: day.end) } catch { AppServices.log.error("用量存档失败：\(String(describing: error))") }
            }
            reload()
        }
    }

    func record(activity event: ActivityDiagnosticReport.Event) {
        Task {
            do { try await activity.record(event) } catch {
                Self.log.error("活动取证没存下：\((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            }
        }
    }

    func sendRecentLogs() async throws {
        guard let outbox else { throw CancellationError() }
        let end = Date.now
        let text = try await Self.capture(from: end.addingTimeInterval(-RecentLogs.window), to: end, title: "最近日志 | CuePad \(AppServices.version)")
        try archive.store(log: text, at: end, kind: "log")
        reload(pushing: false)
        guard await outbox.reconcile(within: Self.sendLimit) else { throw Queued() }
    }

    static let sendLimit = Duration.seconds(30)
    struct Queued: Error {}

    /// 卡住恢复了就附上它前后那段日志（同一个时刻开头，存档里紧挨着那条卡住记录）：卡住期间与之前一分钟。
    /// 没恢复的（被结束）附不上：`OSLogStore` 只读得到本进程这次运行的。
    private func recorded(_ note: FreezeNote) {
        reload()
        guard let seconds = note.seconds else { return }
        Task {
            do {
                let text = try await Self.capture(
                    from: note.start.addingTimeInterval(-Self.beforeFreeze), to: note.start.addingTimeInterval(seconds + 1), title: "卡住前后的日志 | CuePad \(AppServices.version)")
                try archive.store(log: text, at: note.start, kind: "freeze-log")
                reload()
            } catch {
                Self.log.error("卡住前后的日志没存下：\(String(describing: error), privacy: .public)")
            }
        }
    }

    static let beforeFreeze: TimeInterval = 60

    @concurrent private static func capture(from start: Date, to end: Date, title: String) async throws -> String {
        try RecentLogs.text(from: start, to: end, title: title)
    }

    /// 删除全部数据时：存着的诊断与日志一并删掉（它们可能带着你的内容）。
    func erase() throws {
        do { try FileManager.default.removeItem(at: archive.directory) } catch CocoaError.fileNoSuchFile {}
        reload(pushing: false)
    }

    private func reload(pushing: Bool = true) {
        archive.tidy()
        reports = archive.reports()
        if pushing { push() }
    }

    private func push() {
        guard let outbox else { return }
        Task {
            do { try await outbox.reconcile() } catch {
                Self.log.notice("诊断这次没送进 iCloud，过一阵自己再送：\(String(describing: error), privacy: .public)")
            }
        }
    }

    /// MetricKit 在自己的队列上回调；包不是 Sendable，在回调里就转成 JSON（时间按这一刻的本地时区写，`CrashReport` 按本地时区读）。
    private struct Usage: Sendable {
        let start: Date
        let end: Date
        let json: Data

        nonisolated init(_ payload: MXMetricPayload) {
            (start, end) = (payload.timeStampBegin, payload.timeStampEnd)
            json = payload.jsonRepresentation()
        }

        func adding(_ downloads: Downloads) throws -> Data {
            guard !downloads.isEmpty, var usage = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { return json }
            usage["cuepadDownloads"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(downloads))
            return try JSONSerialization.data(withJSONObject: usage, options: [.prettyPrinted, .sortedKeys])
        }
    }

    private final class Subscriber: NSObject, MXMetricManagerSubscriber, Sendable {
        let handler: @Sendable ([Data]) -> Void
        let usage: @Sendable ([Usage]) -> Void

        nonisolated init(handler: @escaping @Sendable ([Data]) -> Void, usage: @escaping @Sendable ([Usage]) -> Void) {
            self.handler = handler
            self.usage = usage
        }

        nonisolated func didReceive(_ payloads: [MXMetricPayload]) { usage(payloads.map(Usage.init)) }

        nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) { handler(payloads.map { $0.jsonRepresentation() }) }
    }
}
