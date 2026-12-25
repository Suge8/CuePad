#if os(iOS)
import CueEditor
import CueStore
import Foundation
import Testing
import UIKit
@testable import CuePad

/// 读写剪贴板的用例都放这里、逐个跑：测试进程里只有一块（`TestApp.pasteboard`），同时跑会互相盖掉。
@MainActor
@Suite(.releasesLibraries, .serialized)
struct PasteboardTests {
    let app = TestApp()

    @Test func 回复框粘贴文件App里复制的PDF_交给附件条_文字区不进字() async throws {
        let files = app.services.store.files
        let pdf = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "季度复盘.pdf")
        try FileManager.default.createDirectory(at: pdf.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4 季度复盘".utf8).write(to: pdf)
        app.pasteboard.itemProviders = [try #require(NSItemProvider(contentsOf: pdf))]

        let field = GrowingTextView(pasteboard: app.pasteboard)
        var incoming: [IncomingFile] = []
        field.files = { incoming += $0 }
        #expect(field.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil))
        field.paste(nil)

        var names: [String] = []
        for file in incoming { names.append(try await DraftFile.store(file, in: files).name) }
        #expect(names == ["季度复盘.pdf"])
        #expect(field.text.isEmpty)
    }

    @Test func iOS上复制_文字与图片按顺序各成一个条目_不记发送记录() async throws {
        let png = pngData()
        let hash = try app.services.store.files.store(png)

        try app.services.copy("前\n![](cuepad://file/\(hash))\n后")

        let items = app.pasteboard.items
        #expect(items.count == 3)
        #expect(items[0]["public.utf8-plain-text"] as? String == "前\n")
        // 系统可能重新编码图片：只确认第二项是这张 4×4 的 PNG
        let image = try #require(app.pasteboard.data(forPasteboardType: "public.png", inItemSet: IndexSet(integer: 1))?.first ?? nil)
        #expect(UIImage(data: image)?.size == CGSize(width: 4, height: 4))
        #expect(items[2]["public.utf8-plain-text"] as? String == "\n后")
        #expect(try RawDB(app.services.location.databaseURL).count("sendRecords") == 0)
    }
}
#endif
