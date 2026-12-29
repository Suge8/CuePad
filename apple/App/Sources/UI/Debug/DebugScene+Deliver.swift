#if DEBUG
import CueStore
import SwiftUI

extension DebugScene {
    static func seedDeliveries(_ store: CueStore) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "cuepad-demo-deliver", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func file(_ name: String, _ data: Data) throws -> URL {
            let url = directory.appending(path: name)
            try data.write(to: url)
            return url
        }

        let landing = try await store.createTask(String(localized: "落地页深浅两版", table: "Demo"))
        try await store.linkCard(landing.id, toSession: "landing")
        try await store.seedAnswer("landing", String(localized: "先出一张方案稿，首屏三档并排：", table: "Demo"), showing: [(try file("draft-hero.png", widePNG()), String(localized: "方案稿", table: "Demo"))])
        let pages = try await store.seedAnswer("landing", String(localized: "定价页首屏做好了，浅色深色各一版：", table: "Demo"), showing: [
            (try file("final-light.html", Data(pricingPage.utf8)), String(localized: "浅色", table: "Demo")),
            (try file("final-dark.html", Data(pricingPage.replacing("</style>", with: darkPricing + "</style>").utf8)), String(localized: "深色", table: "Demo")),
        ])
        _ = try await store.finishTask(
            landing.id, evidence: [String(localized: "浅色深色各一版，按钮对比度都过了 4.5:1", table: "Demo")],
            shots: [CueShot(preview: pages[0].id, look: String(localized: "浅色：专业档描边是推荐", table: "Demo")), CueShot(preview: pages[1].id, look: String(localized: "深色：按钮对比度够", table: "Demo"))])

        let keyboard = try await store.createTask(String(localized: "修好登录页的键盘遮挡", table: "Demo"))
        try await store.linkCard(keyboard.id, toSession: "keyboard")
        let fixes = try await store.seedAnswer("keyboard", String(localized: "登录钮现在露在键盘上方，不再被挡住：", table: "Demo"), showing: [
            (try file("before.png", phonePNG(covered: true)), String(localized: "修复前", table: "Demo")),
            (try file("wip.png", phonePNG(covered: true) + Data("wip".utf8)), String(localized: "中途一版", table: "Demo")),
            (try file("after.png", phonePNG(covered: false)), String(localized: "修复后", table: "Demo")),
        ])
        _ = try await store.finishTask(
            keyboard.id, evidence: [String(localized: "小屏上键盘弹出后登录钮仍可见", table: "Demo"), String(localized: "横竖屏切换不跳动", table: "Demo")],
            shots: [CueShot(preview: fixes[0].id, look: String(localized: "修复前：登录钮被键盘挡住", table: "Demo")), CueShot(preview: fixes[2].id, look: String(localized: "修复后：登录钮露在键盘上方", table: "Demo"))])

        let pricing = try await store.createTask(String(localized: "重做定价区", table: "Demo"))
        try await store.linkCard(pricing.id, toSession: "pricing")
        try await store.seedAnswer("pricing", String(localized: "三档在窄屏改成横滑，不再挤成两行；宽屏还是并排：", table: "Demo"), showing: [
            (try file("pricing.html", Data(pricingPage.utf8)), String(localized: "定价页", table: "Demo")), (try file(String(localized: "定价对比.pdf", table: "Demo"), pricingPDF()), String(localized: "价格对比表", table: "Demo")),
            (try file(String(localized: "宽屏.png", table: "Demo"), widePNG()), String(localized: "宽屏", table: "Demo")), (try file(String(localized: "改动说明.md", table: "Demo"), Data(pricingNotes.utf8)), String(localized: "改动说明", table: "Demo")),
        ])
        _ = try await store.addCueMessage(
            .cue, text: String(localized: "定价区做好了一版，我核对过：三档价格在窄屏下不再挤成两行，年付的折扣标在卡片右上角。还差深色模式，让它接着做。", table: "Demo"),
            task: pricing.id)

        let staging = try file(String(localized: "预发.png", table: "Demo"), stagingOrderPNG()), report = try file(String(localized: "测试报告.pdf", table: "Demo"), reconnectReportPDF())
        let now = Date.now
        var proof = ChatMessage.Tools.Item(kind: .said, target: """
            \(String(localized: "预发上 6 个人都按加入时间排，重连用例也都过了：", table: "Demo"))
            ![\(String(localized: "预发上的发言顺序", table: "Demo"))](\(staging.path))
            ![\(String(localized: "重连测试报告", table: "Demo"))](\(report.path))
            """)
        (proof.record, proof.at) = (UUID(), now)
        let checks = ChatMessage.Tools(steps: 1, items: [.init(kind: .command, target: "pnpm vitest run scheduler"), proof])
        try await writeChat("deploy", [ChatTurn(you: String(localized: "测试都过了就部署", table: "Demo"), tools: checks, asked: now.addingTimeInterval(-180), answered: now)], store: store)
    }

    static func seedScratchFiles(_ store: CueStore) async throws {
        if let kinds = args.allKinds { try await seedAllKinds(store, upTo: Int(kinds)) }
        if let media = args.previewMedia { try await seedPreviewMedia(store, from: media) }
    }

    /// 每批写在一条回答里，声音那批多写一份不在的。给数字只写前 n 批：会话页停在最新处，一屏看到的是最后两三批，换着 n 拍几张就每种都拍到了。
    /// 视频、音频、Office 与 3D 只要扩展名对，内容是占位的字节：系统给不出缩略图、时长时显示的正是类型图标。
    private static func seedAllKinds(_ store: CueStore, upTo count: Int?) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "cuepad-demo-kinds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func file(_ name: String, _ data: Data) throws -> URL {
            let url = directory.appending(path: name)
            try data.write(to: url)
            return url
        }
        let filler = Data("placeholder".utf8)
        let away = phonePNG(covered: true) + Data("away".utf8)
        let batches = try [
            [file(String(localized: "模型.usdz", table: "Demo"), filler), file(String(localized: "还在路上.png", table: "Demo"), away)],
            [file(String(localized: "录音.m4a", table: "Demo"), filler), file(String(localized: "录屏.mov", table: "Demo"), filler)],
            [file(String(localized: "需求.docx", table: "Demo"), filler), file(String(localized: "数据.xlsx", table: "Demo"), filler)],
            [file(String(localized: "汇报.pptx", table: "Demo"), filler), file(String(localized: "报告.pdf", table: "Demo"), reconnectReportPDF())],
            [file(String(localized: "日志.txt", table: "Demo"), Data("12:00 ok\n12:01 retry\n".utf8)), file(String(localized: "改动说明.md", table: "Demo"), Data(pricingNotes.utf8))],
            [file(String(localized: "定价页.html", table: "Demo"), Data(pricingPage.utf8)), file(String(localized: "预发.png", table: "Demo"), stagingOrderPNG())],
            [file(String(localized: "登录改动.diff", table: "Demo"), Data(loginDiff.utf8)), file(String(localized: "评审结论.md", table: "Demo"), Data(review.utf8))],
        ]
        for files in batches.prefix(count ?? batches.count) {
            let shown = files + (files[0].pathExtension == "m4a" ? [directory.appending(path: "gone.png")] : [])
            let works = try await store.seedAnswer("scratch", showing: shown.map { (url: $0, name: $0.deletingPathExtension().lastPathComponent) })
            for work in works where work.name == String(localized: "还在路上.png", table: "Demo") {
                if let stored = store.files.fileURL(for: work.key) { try FileManager.default.removeItem(at: stored) }
            }
        }
    }

    private static func seedPreviewMedia(_ store: CueStore, from directory: String) async throws {
        let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: directory), includingPropertiesForKeys: nil)
        let named = files.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { (url: $0, name: $0.deletingPathExtension().lastPathComponent) }
        try await store.seedAnswer("scratch", showing: named)
    }

    private static var pricingPage: String { """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>
        body{margin:0;font:17px -apple-system,system-ui,sans-serif;background:linear-gradient(160deg,#eef2ff,#fdf2f8);color:#1c1b19;padding:48px}
        h1{font-size:40px;margin:0 0 8px}p{color:#666;margin:0 0 32px}.row{display:flex;gap:20px}
        .card{flex:1;background:#fff;border-radius:18px;padding:28px;box-shadow:0 8px 30px -12px rgba(0,0,0,.2)}
        .card.pro{outline:3px solid #4f46e5}.price{font-size:44px;font-weight:800;margin:12px 0}
        button{width:100%;border:0;border-radius:12px;padding:12px;font-size:16px;background:#4f46e5;color:#fff}
        @media(max-width:600px){body{padding:24px}h1{font-size:30px}.row{flex-direction:column;gap:14px}.card{padding:20px}}
        </style></head><body><h1>\(String(localized: "选一个适合你的方案", table: "Demo"))</h1><p>\(String(localized: "年付立省 20%，随时可以取消。", table: "Demo"))</p><div class="row">
        <div class="card"><b>\(String(localized: "基础", table: "Demo"))</b><div class="price">¥0</div><button>\(String(localized: "开始使用", table: "Demo"))</button></div>
        <div class="card pro"><b>\(String(localized: "专业", table: "Demo"))</b><div class="price">¥68</div><button>\(String(localized: "升级", table: "Demo"))</button></div>
        <div class="card"><b>\(String(localized: "团队", table: "Demo"))</b><div class="price">¥198</div><button>\(String(localized: "联系我们", table: "Demo"))</button></div>
        </div></body></html>
        """ }

    private static let darkPricing = "body{background:#15151c;color:#eee}p{color:#9a9aa6}.card{background:#23232d;box-shadow:none}"

    private static var pricingNotes: String { String(localized: """
        # 定价区改动说明

        ## 改了什么
        - 三档价格卡在窄屏下改成横向滑动，不再挤成两行
        - 年付折扣标挪到卡片右上角
        - 专业档加了描边，作为推荐

        ## 还没做
        - 深色模式的配色
        """, table: "Demo") }
}
#endif
