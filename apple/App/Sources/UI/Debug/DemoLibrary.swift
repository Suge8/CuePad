#if DEBUG
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CueStore
import CueText
import Foundation

/// 只在 Debug 构建、隔离资料库、`-CuePadDemo YES` 时运行。
enum DemoLibrary {
    struct DemoProject {
        var name: String, icon: ProjectIcon, color: String, pinned: Bool, directory: String?, intro: String? = nil
        var cards: [(days: Double, text: String, favorite: Bool)]
    }

    static func seed(_ store: CueStore) async throws {
        let image = try store.files.store(sampleImage())
        let doc = try DebugScene.demoPDF(store).markup
        let docs = doc + "\n" + (try demoLog(store))
        try await seed(store, groups: projects(image: image, doc: doc, docs: docs), tasks: tasks)
        try await seedSubtasks(store)

        let catalog = projects(image: image, doc: doc, docs: docs)
        for project in try await store.projects() {
            if let directory = catalog.first(where: { $0.name == project.name })?.directory {
                try await store.setDirectory(directory, for: project.id)
            }
            if let intro = catalog.first(where: { $0.name == project.name })?.intro {
                try await store.updateProject(project.id) { $0.intro = intro }
            }
        }
        let retired = try await store.createProject(name: String(localized: "旧落地页", table: "Demo"), color: "#8A8A84", icon: ProjectIcon.globe.rawValue)
        _ = try await store.createCard(in: retired.id, body: String(localized: "旧落地页文案\n\n首屏标题与三段卖点。", table: "Demo"))
        try await store.trashProject(retired.id)
        for project in try await store.projects() {
            for card in try await store.cards(in: project.id) where card.body.hasPrefix(String(localized: "旧方案：轮询会话状态", table: "Demo")) || card.body.hasPrefix(String(localized: "产品决策", table: "Demo")) {
                try await store.trashCard(card.id)
            }
        }
        let home = demoHome
        for (index, item) in [("cuepad", String(localized: "规划投送队列的重试边界", table: "Demo")), ("atlas", String(localized: "多 Agent 调度压测", table: "Demo")), ("homepage", String(localized: "首页改版文案", table: "Demo"))].enumerated() {
            try await store.upsertSession(IndexedSession(
                id: "demo-\(index)", path: "/tmp/demo-\(index).jsonl", cwd: "\(home)Project/\(item.0)",
                title: item.1, lastActivityAt: .now.addingTimeInterval(-Double(index + 1) * 5400)), host: "demo-mac")
        }
    }

    /// 每次演示启动都按此刻重记（`recordQuota` 按号覆盖）：只在空库时记一次的话，库放久了全是已过期
    static func seedQuotas(_ store: CueStore) async throws {
        let now = Date.now
        let resetIn = DebugScene.args.quotaOpts.resetIn
        if resetIn > 0 { DebugScene.holdingReady("额度重置（-CuePadQuotaResetIn）") { await Task.wait(for: .seconds(resetIn + 5)) } }
        let remindIn = DebugScene.args.quotaOpts.remindIn
        func window(_ seconds: Int, used: Double, left: TimeInterval, model: String? = nil) -> QuotaWindow {
            QuotaWindow(seconds: seconds, used: used, resetsAt: now.addingTimeInterval(left), model: model)
        }
        func record(_ provider: String, _ windows: [QuotaWindow], scope: String, kind: ModelAccount.Kind = .oauth, details: String? = nil, observedAt: Date? = nil, host: String = "demo-mac") async throws {
            try await store.recordQuota(QuotaReport(
                provider: provider, windows: windows, complete: true, account: ModelAccount(kind: kind, scope: scope), observedAt: observedAt,
                details: try details.map { try JSONDecoder().decode(QuotaDetails.self, from: Data($0.utf8)) }), host: host)
        }
        let (hours5, week) = (5 * 3_600, QuotaWindow.week)
        let weekLeft = remindIn > 0 ? QuotaReminder.lead + remindIn : 4 * 86_400 + 3 * 3_600
        try await record("anthropic", [
            window(hours5, used: 0.68, left: resetIn > 0 ? resetIn : 2 * 3_600 + 14 * 60), window(week, used: 0.38, left: weekLeft),
            window(week, used: 0.12, left: weekLeft, model: "Fable"),
        ], scope: "demo-anthropic", details: #"{"kind":"usage","plan":"Max 20x","values":[]}"#)
        if remindIn > 0 {
            Task {
                await Task.wait(for: .seconds(remindIn + 20))
                await DebugScene.running("额度回落") {
                    _ = try await store.recordQuota(QuotaReport(provider: "anthropic", windows: [window(week, used: 0.45, left: weekLeft)], complete: false, account: ModelAccount(kind: .oauth, scope: "demo-anthropic")), host: "demo-mac")
                }
            }
        }
        try await record("openai-codex", [window(week, used: 0.91, left: 36 * 3_600)], scope: "demo-codex", details: #"{"kind":"usage","plan":"Plus","values":[]}"#)
        guard DebugScene.args.quotaOpts.demo == "many" else { return }
        try await record("claude", [window(hours5, used: 0.12, left: 3 * 3_600 + 40 * 60), window(week, used: 0.19, left: 2 * 86_400 + 9 * 3_600)],
                         scope: "claude", details: #"{"kind":"usage","plan":"Max 5x","values":[]}"#)
        try await record("codex", [window(week, used: 0.35, left: 4 * 86_400)], scope: "codex", details: #"{"kind":"usage","plan":"Pro","values":[]}"#)
        try await record("grok", [window(week, used: 0.03, left: 4 * 86_400 + 6 * 3_600)], scope: "grok", details: #"{"kind":"usage","plan":"X Premium+","values":[]}"#)
        try await record("anthropic", [window(hours5, used: 0, left: 5 * 3_600), window(week, used: 1, left: 3 * 86_400 + 2 * 3_600)],
                         scope: "demo-anthropic-alt", details: #"{"kind":"usage","plan":"Pro","values":[]}"#)
        try await record("anthropic", [window(hours5, used: 0.29, left: 4 * 3_600), window(week, used: 0.44, left: 5 * 86_400)],
                         scope: "demo-anthropic-studio", details: #"{"kind":"usage","plan":"Max 5x","values":[]}"#, observedAt: now.addingTimeInterval(-3 * 3_600), host: "demo-mac-studio")
        try await record("openrouter", [], scope: "demo-openrouter", kind: .apiKey, details: #"{"kind":"balance","balance":"$12.40","values":[]}"#)
        try await record("agy", [window(week, used: 0.78, left: 2 * 86_400 + 5 * 3_600)], scope: "agy")
    }

    private static func seedSubtasks(_ store: CueStore) async throws {
        let tasks = try await store.tasks(.todo).flatMap(\.tasks)
        if let timeout = tasks.first(where: { $0.body.hasPrefix(String(localized: "投送队列超时报错不发键", table: "Demo")) }) {
            try await store.updateCard(timeout.id) { $0.rest = String(localized: "投送超时时先重试一次，还失败再报错，并在提示里写明原因", table: "Demo") }
        }
        if let release = tasks.first(where: { $0.body.hasPrefix(String(localized: "发版 1.5", table: "Demo")) }) {
            for step in [
                String(localized: "挪到新分支\n把这批改动挪到新分支上", table: "Demo"), String(localized: "写提交说明\n按改动写一段提交说明", table: "Demo"),
                String(localized: "打 1.5 的标签", table: "Demo"),
            ] {
                _ = try await store.createTask(step, under: release.id)
            }
        }
        guard let order = tasks.first(where: { $0.body.hasPrefix(String(localized: "发言轮次乱序", table: "Demo")) }) else { return }
        for (step, rest) in [
            (String(localized: "复现乱序", table: "Demo"), String(localized: "跑一下 scheduler 的测试，找出 5 人以上时谁被排到了最前\n先别改代码，告诉我原因和改法", table: "Demo")),
            (String(localized: "改成按首次加入时间排序", table: "Demo"), String(localized: "按首次加入时间排序，把断言也改了，再跑一遍", table: "Demo")),
            (String(localized: "补 3 个重连用例", table: "Demo"), String(localized: "改完补 3 个重连用例，覆盖断线、超时、换设备", table: "Demo")),
            (String(localized: "部署到预发环境", table: "Demo"), String(localized: "测试都过了就部署到预发环境", table: "Demo")),
        ] {
            _ = try await store.createTask(step + "\n" + rest, under: order.id)
        }
    }

    static func seed(_ store: CueStore, groups: [DemoProject], tasks: [DemoTask]) async throws {
        let named = groups.filter { !$0.name.isEmpty }
        func index(of name: String?) -> Int? { name.flatMap { name in named.firstIndex { $0.name == name } } }
        let now = Date.now
        let cards = groups.flatMap { group in
            group.cards.map {
                SeedCard(project: index(of: group.name), body: $0.text, pinned: $0.favorite, modifiedAt: now - $0.days * 86_400, folder: folder(of: $0.text, in: group))
            }
        } + tasks.map { SeedCard(project: index(of: $0.project), body: $0.text, modifiedAt: now - ($0.done ?? 0) * 86_400, kind: $0.done == nil ? .task : .doneTask) }
        try await store.seed(
            projects: named.map { SeedProject(name: $0.name, icon: $0.icon.rawValue, color: $0.color, pinned: $0.pinned) }, cards: cards)
    }

    /// CuePad 这个项目里同一类的灵感收进文件夹：认标题的开头。
    private static func folder(of text: String, in group: DemoProject) -> String? {
        let kinds = [
            (String(localized: "想法", table: "Demo"), String(localized: "想法：", table: "Demo")), (String(localized: "评审", table: "Demo"), String(localized: "评审：", table: "Demo")),
        ]
        return group.name == "CuePad" ? kinds.first { text.hasPrefix($0.1) }?.0 : nil
    }

    static var demoHome: String {
        #if os(macOS)
        let root = ProcessInfo.processInfo.environment[LibraryLocation.environmentKey].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.temporaryDirectory.appending(path: "cuepad-demo", directoryHint: .isDirectory)
        return root.appending(path: "home/", directoryHint: .isDirectory).path(percentEncoded: false)
        #else
        "/Users/demo/"
        #endif
    }

    private static func demoLog(_ store: CueStore) throws -> String {
        let name = String(localized: "桥接日志.txt", table: "Demo")
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        try Data("12:04:31 bridge: socket closed (code 54)\n12:04:32 bridge: reconnect in 2s\n".utf8).write(to: url)
        return CueFormat.markup(key: try store.files.store(fileAt: url), name: name)
    }

    private static func sampleImage() -> Data {
        let width = 960, height = 600
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        func fill(_ rect: CGRect, radius: CGFloat, _ gray: (CGFloat, CGFloat, CGFloat, CGFloat)) {
            context.setFillColor(red: gray.0, green: gray.1, blue: gray.2, alpha: gray.3)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        let ink = (0.11, 0.106, 0.098)
        fill(CGRect(x: 0, y: 0, width: width, height: height), radius: 0, (0.94, 0.93, 0.91, 1))
        for (index, frame) in [
            CGRect(x: 40, y: 90, width: 270, height: 170), CGRect(x: 340, y: 90, width: 270, height: 230),
            CGRect(x: 640, y: 90, width: 270, height: 140), CGRect(x: 40, y: 290, width: 270, height: 250),
        ].enumerated() {
            fill(frame, radius: Radius.card, (0.99, 0.985, 0.97, 1))
            fill(CGRect(x: frame.minX + 20, y: frame.minY + 22, width: 120 + CGFloat(index) * 20, height: 14), radius: Radius.chip, (ink.0, ink.1, ink.2, 0.85))
            for line in 0..<3 {
                fill(CGRect(x: frame.minX + 20, y: frame.minY + 54 + CGFloat(line) * 22, width: frame.width - 60 - CGFloat(line) * 30, height: 9),
                     radius: Radius.chip, (ink.0, ink.1, ink.2, 0.3))
            }
        }
        fill(CGRect(x: 40, y: 30, width: 180, height: 26), radius: Radius.chip, (ink.0, ink.1, ink.2, 1))
        return encode(context.makeImage()!)
    }

    nonisolated static func encode(_ image: CGImage, as type: UTType = .png, quality: Double? = nil) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}
#endif
