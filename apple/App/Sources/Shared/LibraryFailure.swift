import CueStore
import Foundation

struct LibraryFailure: Equatable, Sendable {
    let reason: String
    let location: LibraryLocation?
    let version: Int?

    init(reason: String, location: LibraryLocation?) {
        self.reason = reason
        self.location = location
        version = location.flatMap { CueStore.schemaVersion(of: $0.databaseURL) }
    }

    private var path: String? { location?.databaseURL.path }

    init(_ error: any Error, location: LibraryLocation?) {
        self.init(reason: (error as? any LocalizedError)?.errorDescription ?? "\(error)", location: location)
    }

    var newerLibrary: Bool { version.map { $0 > CueStore.supportedSchemaVersions.upperBound } ?? false }

    var olderLibrary: Bool { version.map { $0 > 0 && $0 < CueStore.supportedSchemaVersions.lowerBound } ?? false }

    /// 太旧的库、这台登着 iCloud：内容在 iCloud 里有一份，可以把旧库挪开、重新下载（`setAside`）。
    func redownloadable() async -> Bool {
        guard olderLibrary, let location else { return false }
        return await AppServices.iCloudSignedIn(location)
    }

    /// 旧库连同它的附件挪进原目录里的一个文件夹，下次打开建新库、从 iCloud 追赶，附件按需重新取。
    func setAside() throws {
        guard let location else { return }
        _ = try CueStore.setAside(location, at: .now)
    }

    func summary(redownload: Bool) -> String {
        if newerLibrary { return String(localized: "这份资料库由更新版本的 CuePad 创建，请先更新 CuePad。你的内容没有改动。") }
        if olderLibrary, redownload {
            #if os(macOS)
            if let folder = location.map({ UserHome.shown($0.directory.path) }) {
                return String(localized: "这份资料库由更早版本的 CuePad 创建，当前版本无法升级。你可以从 iCloud 重新下载内容。旧资料库会移到「\(folder)」里以 cuepad-old 开头的文件夹，没有同步的改动只在旧资料库里。")
            }
            #else
            // 库在 App Group 容器里，"文件"里看不到，写路径没用
            return String(localized: "这份资料库由更早版本的 CuePad 创建，当前版本无法升级。你可以从 iCloud 重新下载内容。旧资料库会移到 CuePad 资料库里的另一个文件夹，没有同步的改动只在旧资料库里。")
            #endif
        }
        if olderLibrary { return String(localized: "这份资料库由更早版本的 CuePad 创建，当前版本无法升级。你的内容没有改动，请导出诊断并发给开发者。") }
        return String(localized: "资料库打开失败，你的内容没有改动。")
    }

    var diagnostics: String {
        """
            CuePad 资料库诊断
            原因：\(reason)
            库文件：\(path ?? "位置解析不出来")
            库结构版本：\(version.map(String.init) ?? "读不出来")（这个版本支持 \(CueStore.supportedSchemaVersions.lowerBound)–\(CueStore.supportedSchemaVersions.upperBound)）
            CuePad：\(AppServices.version)
            """
    }
}
