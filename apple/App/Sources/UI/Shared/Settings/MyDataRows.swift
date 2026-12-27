import CueStore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 设置里"我的数据"：导出全部内容、删除全部数据。三端同一组；删除就地确认（不弹系统警告框），确认里给"先导出"。
struct MyDataRows: View {
    /// 装着这几行的那一组：确认展开后滚到它整组可见。
    static let group = "myData"

    let scroll: ScrollViewProxy
    @State private var exporting = LibraryExporting()

    var body: some View {
        ExportRow(exporting: exporting)
        EraseRow(exporting: exporting, scroll: scroll)
    }
}

/// 导出的结果（正在导只看 `AppServices.libraryWork`）：两行共用（删除的确认里也能先导出）。Mac 选一个文件夹写进去；手机与 iPad 打成一个 zip 交给系统分享（存到"文件"、隔空投送）。
@Observable
final class LibraryExporting {
    enum Phase: Equatable {
        case idle
        case done(folder: URL?, missing: Int)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    #if os(iOS)
    let sharing = InspirationSharing()
    #endif

    func start(_ services: AppServices) {
        Task {
            #if os(macOS)
            guard let parent = await FilePicker.folder(message: "选择一个文件夹，导出内容会放在其中的新文件夹里") else { return }
            await run {
                try await services.exportLibrary(into: parent) { .done(folder: $0.folder, missing: $0.missing) }
            }
            #else
            let files: InspirationFiles
            do { files = try InspirationFiles() } catch { return phase = .failed(String(localized: "这台设备的临时空间无法写入")) }
            await run {
                let (zip, missing) = try await services.exportLibrary(into: files.directory) { (try await Self.zip($0.folder), $0.missing) }
                sharing.present(InspirationPayload(files: files, urls: [zip]))
                return .done(folder: nil, missing: missing)
            }
            #endif
        }
    }

    private func run(_ work: () async throws -> Phase) async {
        phase = .idle
        do {
            phase = try await work()
        } catch {
            AppServices.log.error("导出没做成：\(String(describing: error), privacy: .public)")
            phase = .failed(String(localized: "导出失败：\(error.localizedDescription)"))
        }
    }

    #if os(iOS)
    /// 系统把文件夹打成 zip（`NSFileCoordinator` 的 `forUploading`）：分享与"存到文件"都只认单个文件。
    @concurrent private static func zip(_ folder: URL) async throws -> URL {
        let target = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + ".zip")
        var failure: NSError?
        var copied: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &failure) { zipped in
            copied = Result { try FileManager.default.moveItem(at: zipped, to: target); return target }
        }
        if let failure { throw failure }
        try FileManager.default.removeItem(at: folder)
        return try copied.get()
    }
    #endif
}

private struct ExportRow: View {
    let exporting: LibraryExporting
    @Environment(AppServices.self) private var services

    var body: some View {
        let (tone, status) = describe
        SettingRow(title: "导出灵感、任务与附件", tone: tone, busy: working, status: status) {
            #if os(macOS)
            if case .done(let folder?, _) = exporting.phase {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }.settingAction()
            }
            #endif
            Button(working ? "正在导出…" : "导出…") { exporting.start(services) }
                .settingAction()
                .disabled(services.libraryWork != nil)
        }
        #if os(iOS)
        .background {
            if let session = exporting.sharing.session { InspirationSystemShare(session: session).id(session.id) }
        }
        #endif
    }

    private var working: Bool { services.libraryWork == .exporting }

    private var describe: (StatusTone, Dotted?) {
        switch exporting.phase {
        case .idle: (.calm, nil)
        case .done(_, let missing) where missing > 0:
            (.notice, Dotted(String(localized: "\(missing) 个附件没有导出：这台设备上没有，也无法从 iCloud 下载。请等同步完成后重新导出")))
        case .done(let folder?, _): (.calm, Dotted(String(localized: "已存到 \(UserHome.shown(folder.path))")))
        case .done(nil, _): (.calm, nil)
        case .failed(let reason): (.failure, Dotted(reason))
        }
    }
}

/// 删除全部数据：点"删除…"在原处展开后果与确认，不弹框；确认里先给"导出…"。
private struct EraseRow: View {
    let exporting: LibraryExporting
    let scroll: ScrollViewProxy
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var confirming = DebugHooks.eraseConfirming
    @State private var phase = Phase.idle
    /// 正在删的那一种：删到一半同步的状态就变了，确认的话不跟着变
    @State private var erasing: EraseScope?

    private enum Phase: Equatable {
        case idle
        case done(EraseScope)
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            SettingRow(title: "删除全部数据", tone: tone, busy: services.libraryWork == .erasing, status: status) {
                if !confirming {
                    Button("删除…", role: .destructive) { confirming = true }.settingAction()
                }
            }
            if confirming {
                confirmation.transition(Motion.surface(from: .top))
            }
        }
        .animation(Motion.spatial(Motion.fade), value: confirming)
        .onChange(of: confirming) {
            guard confirming else { return }
            withAnimation(Motion.spatial(Motion.fade)) { scroll.scrollTo(MyDataRows.group) }
        }
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            Text(verbatim: consequence)
                .font(Typography.secondary)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            ActionRow {
                Button(services.libraryWork == .exporting ? "正在导出…" : "先导出…") { exporting.start(services) }
                    .disabled(busy)
            } content: {
                Button("取消") { confirming = false }
                    .disabled(services.libraryWork == .erasing)
                Button("删除全部数据", role: .destructive, action: erase)
                    .buttonStyle(ControlButtonStyle(kind: .primary, size: .compact))
                    .disabled(busy)
            }
            .buttonStyle(ControlButtonStyle(size: .compact))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var busy: Bool { services.libraryWork != nil }

    private var scope: EraseScope { erasing ?? services.eraseScope }

    private var consequence: String {
        switch scope {
        case .withCloud: String(localized: "将删除本机与 iCloud 里的灵感、任务、项目、附件与 Cue 的记忆，无法恢复。Agent 的会话记录不受影响，其他设备会在下次同步时询问你")
        case .notSyncing: String(localized: "iCloud 未同步，只删除本机的灵感、任务、项目、附件与 Cue 的记忆，无法恢复。iCloud 里如有数据，请登录对应账号再删除")
        case .accountSwitched: String(localized: "iCloud 账号已更换，只清除本机的灵感、任务、项目、附件与 Cue 的记忆，未上传的无法恢复。之后会换成当前账号的内容")
        }
    }

    private var tone: StatusTone {
        if case .failed = phase { return .failure }
        return .calm
    }

    private var status: Dotted? {
        if services.libraryWork == .erasing { return Dotted(String(localized: "正在删除…")) }
        return switch phase {
        case .idle: nil
        case .done(.accountSwitched): Dotted(String(localized: "原有内容已删除，当前 iCloud 账号的内容会陆续出现"))
        case .done: Dotted(String(localized: "已删除全部数据"))
        case .failed(let reason): Dotted(reason)
        }
    }

    private func erase() {
        let scope = services.eraseScope
        phase = .idle
        erasing = scope
        Task {
            defer { erasing = nil }
            do {
                try await services.eraseAllData(scope)
                confirming = false
                phase = .done(scope)
            } catch {
                AppServices.log.error("删除全部数据没做成：\(String(describing: error), privacy: .public)")
                phase = .failed(AppServices.eraseFailure(error))
            }
        }
    }
}
