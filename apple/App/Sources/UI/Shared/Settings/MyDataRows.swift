import CueStore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 设置里"我的数据"：导出全部内容、删除全部数据。三端同一组；删除就地确认（不弹系统警告框），确认里给"先导出"。
struct MyDataRows: View {
    /// 装着这几行的那张卡：确认展开后滚到它整张可见。
    static let cardID = "myData"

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
            guard let parent = await FilePicker.folder(message: "选一个文件夹，导出的内容放在里面新建的文件夹里") else { return }
            await run {
                try await services.exportLibrary(into: parent) { .done(folder: $0.folder, missing: $0.missing) }
            }
            #else
            let files: InspirationFiles
            do { files = try InspirationFiles() } catch { return phase = .failed(String(localized: "这台设备的临时空间写不进去")) }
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
            phase = .failed(String(localized: "没导出成：\(error.localizedDescription)"))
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
        SettingRow(title: "导出全部内容", tone: tone, busy: working, status: status) {
            #if os(macOS)
            if case .done(let folder?, _) = exporting.phase {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }.settingAction()
            }
            #endif
            Button(working ? "正在导出…" : "导出…") { exporting.start(services) }
                .settingAction()
                .disabled(services.libraryWork != nil)
        } help: {
            SettingBubble(title: "导出全部内容") {
                Text(verbatim: String(localized: "导出成一个文件夹，离开 CuePad 也读得懂：每个项目一个文件夹，任务是一份勾选清单，每条灵感一个 Markdown 文件，附件是原文件；另有 Cue 记得的事与你们的对话"))
                Text(verbatim: String(localized: "会话的对话记录在各家 Agent 自己的文件里（比如 ~/.claude、~/.codex），不在导出里；回收站里的也不导出"))
            }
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
            (.notice, Dotted(String(localized: "\(missing) 个附件没导出：不在这台设备上，也没能从 iCloud 取到，可能还没同步完。等同步完再导一次；正文里的链接照留")))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            } help: {
                SettingBubble(title: "删除全部数据") {
                    if scope == .accountSwitched {
                        Text(verbatim: consequence)
                    } else {
                        Text(verbatim: String(localized: "删掉这台设备上的资料库、附件与诊断日志，以及 iCloud 里 CuePad 的全部记录。设置（外观、快捷键、开关）留着"))
                        Text(verbatim: String(localized: "别的设备下次同步时会停下，问你是跟着清空，还是把它那一份传回 iCloud：不会自己清空，也不会自己传回去"))
                    }
                    Text(verbatim: String(localized: "会话的对话记录在各家 Agent 自己的文件里，不受影响"))
                }
            }
            if confirming {
                confirmation.transition(Motion.surface(from: .top, reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.spatial(Motion.fade, reduceMotion: reduceMotion), value: confirming)
        .onChange(of: confirming) {
            guard confirming else { return }
            withAnimation(Motion.spatial(Motion.fade, reduceMotion: reduceMotion)) { scroll.scrollTo(MyDataRows.cardID) }
        }
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            Text(verbatim: consequence)
                .font(Typography.secondary)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.item) {
                Button(services.libraryWork == .exporting ? "正在导出…" : "先导出…") { exporting.start(services) }
                    .disabled(busy)
                Spacer(minLength: Spacing.item)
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
        case .withCloud: String(localized: "这台设备上的灵感、任务、项目、附件与 Cue 的记忆，连同 iCloud 里的这些都会删掉，删了找不回来。别的设备下次同步时会停下来问你")
        case .notSyncing: String(localized: "iCloud 没在同步，只删这台设备上的灵感、任务、项目、附件与 Cue 的记忆，删了找不回来。iCloud 里若还有，登录那个账号后再删一次")
        case .accountSwitched: String(localized: "iCloud 账号换了，只清这台设备上的灵感、任务、项目、附件与 Cue 的记忆，还没传到 iCloud 的找不回来。现在登录的这个账号在 iCloud 里的内容不动，清完后这台会换上它的内容")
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
        case .done(.accountSwitched): Dotted(String(localized: "这台原来的内容已删除，现在登录的 iCloud 账号的内容会陆续出现"))
        case .done: Dotted(String(localized: "已删除，CuePad 回到了刚装好的样子"))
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
