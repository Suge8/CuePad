import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct PreviewReplyTests {
    @Test func 引用的作品随下一句发出_同批注一起_同一份不重复() async throws {
        let app = TestApp()
        let store = app.services.store
        try await StateRecorder(store: store, hostID: "mac").update(sessionID: "s", state: .settled, title: "s")
        let session = try #require(try await store.sessionPage(.live).items.first?.state)
        let folder = FileManager.default.temporaryDirectory.appending(path: "preview-reply-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["login.diff", "review.md"].map { folder.appending(path: $0) }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        let previews = try await store.seedAnswer("s", showing: zip(files, ["改动：错误提示", "评审结论"]).map { (url: $0, name: $1) })
        let workspace = Workspace(services: app.services), batch = UUID()

        workspace.quote(previews[0], in: batch, of: session.id)
        workspace.quote(previews[1], in: batch, of: session.id)
        workspace.quote(previews[0], in: batch, of: session.id)
        #expect(workspace.replyFocus == session.id)
        var draft = app.services.settings.replyDraft(for: session.id)
        #expect(draft.notes.map(\.quote) == ["改动：错误提示", "评审结论"] && draft.notes.allSatisfy { $0.entry == batch })
        let digest = try await SessionDigest.read(session.id, sessionID: session.sessionID, from: store)
        #expect(draft.notes.map { $0.quoted(in: digest.previews)?.key } == previews.map(\.key))

        draft.notes.insert(ReplyNote(entry: UUID(), run: 0, location: 0, quote: "改动都在 login/ 下", note: "好"), at: 0)
        draft.text = "按这个改"
        let request = try await workspace.said(draft, to: session, mode: .send)
        #expect(request.said == """
            对你回答的批注（「」里是原话摘录）：
            「改动都在 login/ 下」好

            作品「改动：错误提示」和作品「评审结论」：按这个改
            """)
        #expect(request.content.contains("[改动：错误提示](\(previews[0].key))") && request.content.contains("[评审结论](\(previews[1].key))"), "跟着带上他看的各是存下的哪一份")
        #expect(request.attachmentKeys.isEmpty, "不算他带的附件：原件不在那台 Mac 上也照样发得出去")

        try await store.pruneMessages(olderThan: 0, now: .now.addingTimeInterval(60))
        let expired = try await SessionDigest.read(session.id, sessionID: session.sessionID, from: store)
        #expect(expired.previews.isEmpty && draft.notes.allSatisfy { $0.quoted(in: expired.previews) == nil })
        #expect(draft.notes.compactMap(\.kind) == [.diff, .markdown])
        #expect(try await workspace.said(draft, to: session, mode: .send).content.hasSuffix("作品「改动：错误提示」和作品「评审结论」：按这个改"), "早已清掉的只说名字")

        app.services.settings.setReplyDraft(ComposerDraft(), for: session.id)
        workspace.quote(previews[1], in: batch, of: session.id)
        let only = app.services.settings.replyDraft(for: session.id)
        #expect(!only.isEmpty(accepting: .reply) && only.stored == "作品「评审结论」")
        app.services.settings.removeReplyNote(only.notes[0].id, in: session.id)
        #expect(app.services.settings.replyDraft(for: session.id).isEmpty(accepting: .reply))

        let settings = app.services.settings
        settings.annotate(previews[0], "按钮再大一点", in: batch, for: session.id)
        settings.annotate(previews[1], " 第二处听你的 ", in: batch, for: session.id)
        settings.annotate(previews[0], "按钮改成通栏", in: batch, for: session.id)
        var noted = settings.replyDraft(for: session.id)
        noted.text = "改完发我"
        #expect(try await workspace.said(noted, to: session, mode: .send).said == """
            作品「改动：错误提示」：按钮改成通栏
            作品「评审结论」：第二处听你的

            改完发我
            """)
        settings.annotate(previews[0], "", in: batch, for: session.id)
        #expect(settings.replyDraft(for: session.id).notes.map(\.quote) == ["评审结论"])
    }

    #if os(macOS)
    @Test func 同一个名字先后两版_批注旧的那份_Agent收到的是旧那份() async throws {
        let app = TestApp(), store = app.services.store, settings = app.services.settings
        let atlas = try await app.host.connect("atlas", cwd: "/work/atlas")
        try await StateRecorder(store: store, hostID: TestApp.hostID).update(sessionID: "atlas", state: .settled, title: "atlas")
        let file = FileManager.default.temporaryDirectory.appending(path: "preview-reply-\(UUID().uuidString)/home.png")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var versions: [PreviewItem] = []
        for version in ["蓝色的首页", "绿色的首页"] {
            try Data(version.utf8).write(to: file)
            versions += try await store.seedAnswer("atlas", version, showing: [(url: file, name: "首页")])
        }
        let session = try #require(try await store.sessionState("atlas"))
        settings.annotate(versions[0], "用回这个颜色", in: UUID(), for: session.id)
        try await app.services.executor.start()
        await Workspace(services: app.services).reply(to: SessionAddress(session), commands: [], from: settings.replyDraftBinding(for: session.id), accepting: .reply).value

        try await eventually("交给了 Agent") { !atlas.messages.isEmpty }
        let sent = try #require(atlas.messages.first?.text), path = try #require(store.files.fileURL(for: versions[0].key)).path(percentEncoded: false)
        #expect(sent.hasPrefix("作品「首页」：用回这个颜色\n［CuePad］") && sent.contains("[首页](\(path))") && !sent.contains(versions[1].hash), "\(sent)")
        #expect(try String(contentsOf: URL(filePath: path), encoding: .utf8) == "蓝色的首页")
        #expect(AgentNote.removed(from: sent) == "作品「首页」：用回这个颜色", "对话里照旧只有他说的话")
        await app.services.executor.beginStop()()
    }
    #endif
}
