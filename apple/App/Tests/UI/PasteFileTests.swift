#if os(iOS)
import CueEditor
import CueStore
import Foundation
import Synchronization
import Testing
import UIKit
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct PasteFileTests {
    let app = TestApp()

    @Test func 回复框粘贴文件App里复制的PDF_交给附件条_文字区不进字() async throws {
        let files = app.services.store.files
        let pdf = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "季度复盘.pdf")
        try FileManager.default.createDirectory(at: pdf.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4 季度复盘".utf8).write(to: pdf)
        let pasteboard = app.pasteboard
        // 这条在主干偶发红在"取不出 PDF"（#187）：进程里别处新建剪贴板时必现，根因没定。红的时候把这一段剪贴板报了什么、各在第几毫秒带进报错
        let trail = Mutex<[String]>([]), began = ContinuousClock.now, ours = ObjectIdentifier(pasteboard)
        let note: @Sendable (String) -> Void = { what in trail.withLock { $0.append("\(Int((ContinuousClock.now - began) / .milliseconds(1)))ms \(what)") } }
        let watching = NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: nil) { change in
            let mine = change.object.map { ObjectIdentifier($0 as AnyObject) } == ours
            note("\(mine ? "这一块" : "别的剪贴板")报变了\(change.userInfo?[UIPasteboard.changedTypesAddedUserInfoKey] == nil ? "" : "（带新增种类）")")
        }
        defer { NotificationCenter.default.removeObserver(watching) }
        // 刚写进新建的剪贴板就去读，条目的内容取不出来（种类读得到）：等它报"变了"再粘
        let written = NotificationCenter.default.notifications(named: UIPasteboard.changedNotification)
        note("写入")
        pasteboard.itemProviders = [try #require(NSItemProvider(contentsOf: pdf))]
        for await _ in written { break }

        let field = GrowingTextView(pasteboard: pasteboard)
        var incoming: [IncomingFile] = []
        field.files = { incoming += $0 }
        #expect(field.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil))
        note("粘贴")
        field.paste(nil)

        var names: [String] = []
        do {
            for file in incoming { names.append(try await DraftFile.store(file, in: files).name) }
        } catch {
            note("取内容失败")
            Issue.record("剪贴板这一段的经过：\(trail.withLock { $0 }.joined(separator: "；"))")
            throw error
        }
        #expect(names == ["季度复盘.pdf"])
        #expect(field.text.isEmpty)
    }
}
#endif
