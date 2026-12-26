#if DEBUG
import CueStore
import CueText
import SwiftUI

extension DebugScene {
    struct ChatTurn {
        var you: String
        var pi: String?
        var tools: ChatMessage.Tools?
        var asked: Date
        var answered: Date
        /// 点了名的、叫它来的这句：那条投送
        var delivery: UUID?
    }

    static func writeChat(_ sessionID: String, _ turns: [ChatTurn], store: CueStore) async throws {
        var messages: [ChatMessage] = []
        for (index, turn) in turns.enumerated() {
            messages.append(ChatMessage(
                sessionID: sessionID, entryID: "u\(index)", seq: Int64(index * 2), role: .user, text: turn.you, at: turn.asked, deliveryID: turn.delivery))
            if let reply = turn.pi {
                messages.append(ChatMessage(
                    sessionID: sessionID, entryID: "p\(index)", seq: Int64(index * 2 + 1), role: .pi, text: reply, at: turn.answered,
                    tools: turn.tools, roundStartedAt: turn.asked))
            }
        }
        let done = turns.last { $0.pi != nil }
        let pending = turns.last.flatMap { $0.pi == nil ? $0 : nil }
        try await store.writeTranscript(SessionTranscript(
            sessionID: sessionID, messages: messages,
            recap: Recap(lastPrompt: done?.you, lastReply: done?.pi, pendingPrompt: pending?.you, pendingTools: pending?.tools, answeredAt: done?.answered)))
    }

    static let notesWeek = ChatMessage.Tools(
        steps: 7,
        items: [
            .init(kind: .read, target: "notes/2026-W39.md"), .init(kind: .read, target: "notes/2026-W40.md"), .init(kind: .read, target: "notes/inbox.md"),
            .init(kind: .edit, target: "notes/2026-W40.md", added: 18, removed: 4), .init(kind: .edit, target: "notes/todo.md", added: 3),
            .init(kind: .command, target: "git status --short"), .init(kind: .command, target: "make lint-notes", failed: true),
        ]).timed([0, 0, 0, 0, 0, 0.2, 6.4])

    static let testRun: ChatMessage.Tools = {
        var tools = ChatMessage.Tools(
            steps: 4,
            items: [
                .init(kind: .read, target: "scheduler/queue.ts"),
                .init(kind: .said, target: String(localized: "队列按 `joinedAt` 排序，重连的人会拿到新的时间戳。先把断言补全，再跑一遍看还有没有别的失败。", table: "Demo")),
                .init(kind: .edit, target: "scheduler/queue.test.ts", added: 2, removed: 1),
                .init(kind: .command, target: "pnpm vitest run scheduler"), .init(kind: .command, target: "pnpm vitest run scheduler --reporter=verbose", failed: true),
            ], cache: .init(recached: 182_400, context: 190_300))
        return called(tools, "demo-step").timed([0, 0.1, 14.2, 38.6])
    }()

    static func called(_ tools: ChatMessage.Tools, _ prefix: String) -> ChatMessage.Tools {
        var tools = tools
        for (step, index) in tools.steppedItems.enumerated() { tools.items[index].calls = ["\(prefix)-\(step)"] }
        return tools
    }

    private static var demoSteps: [(id: String, arguments: [String: String], output: String)] {
        let verbose = [
            " ❯ scheduler/order.test.ts > keeps first-join order after reconnect",
            "   AssertionError: expected [ 'sora', 'lin', 'jie', 'mia', 'wang', 'ito' ] to deeply equal [ 'lin', 'jie', 'mia', 'wang', 'sora', 'ito' ]",
            " ❯ scheduler/order.test.ts > login callback retries through the new gateway", "   Error: timeout of 5000ms exceeded (gateway: legacy)", "",
            " Test Files  1 failed | 1 passed (2)", "      Tests  2 failed | 10 passed (12)", "   Duration  1.84s",
        ].joined(separator: "\n")
        return [
            ("demo-step-0", ["path": "scheduler/queue.ts"], "export function sortQueue(queue: Participant[]) {\n  return [...queue].sort((a, b) => a.joinedAt - b.joinedAt)\n}"),
            ("demo-step-1", [
                "path": "scheduler/queue.test.ts", "oldText": "  expect(order(room)).toEqual(joined)",
                "newText": "  expect(order(room)).toEqual(firstJoined)\n  expect(order(rejoin(room, 5))).toEqual(firstJoined)",
            ], "Successfully replaced text in scheduler/queue.test.ts."),
            ("demo-step-2", ["command": "pnpm vitest run scheduler"], " ✓ scheduler/queue.test.ts (10)\n ❯ scheduler/order.test.ts (2)\n\n Test Files  1 failed | 1 passed (2)\n      Tests  2 failed | 10 passed (12)"),
            ("demo-step-3", ["command": "pnpm vitest run scheduler --reporter=verbose 2>&1 | tail -20"], verbose),
            ("demo-live-3", ["command": "pnpm tsc --noEmit"], [
                "scheduler/queue.ts:12:35 - error TS18048: 'a.firstJoinedAt' is possibly 'undefined'.",
                "", "12   return [...queue].sort((a, b) => a.firstJoinedAt - b.firstJoinedAt)", "                                     ~~~~~~~~~~~~~~~", "",
                "Found 1 error in scheduler/queue.ts:12",
            ].joined(separator: "\n")),
            ("demo-live-4", ["command": "pnpm tsc --noEmit"], "Found 0 errors."),
        ]
    }

    /// 手机上的演示 Mac 没有读会话文件的那一层（CueBridge 只在 Mac 上），照种下的那几步直接答
    static func demoStepDetail(_ calls: [String]) -> ToolCallDetail {
        let steps = demoSteps.filter { calls.contains($0.id) }
        let commands = steps.compactMap { $0.arguments["command"] }
        return ToolCallDetail(command: commands.isEmpty ? nil : commands.joined(separator: "\n"), output: steps.map(\.output).joined(separator: "\n")).fitted()
    }

    static func seedStepFile(_ store: CueStore, host: String) async throws {
        let lines: [[String: Any]] = demoSteps.flatMap { step -> [[String: Any]] in
            [["type": "message", "message": ["role": "assistant", "content": [["type": "toolCall", "id": step.id, "arguments": step.arguments]]]],
             ["type": "message", "message": ["role": "toolResult", "toolCallId": step.id, "content": [["type": "text", "text": step.output]]]]]
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "cuepad-demo-atlas.jsonl")
        try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        try await store.upsertSessions(
            [SessionUpsert(session: IndexedSession(id: "atlas", path: file.path, cwd: args.layoutOpts.sessionDirectory ?? "", lastActivityAt: .now), checkpoint: nil, transcript: nil)], host: host)
    }

    static var loginPage: String { """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(String(localized: "登录", table: "Demo"))</title><style>
        body{margin:0;min-height:100vh;display:grid;place-items:center;font:16px -apple-system,system-ui,sans-serif;background:linear-gradient(160deg,#eef2ff,#fdf2f8);color:#1c1b19}
        main{width:min(86vw,360px);padding:28px;border-radius:20px;background:#fff;box-shadow:0 10px 40px #4f46e522}
        h1{margin:0 0 4px;font-size:24px} p{margin:0 0 20px;color:#6b7280}
        input{width:100%;box-sizing:border-box;margin-bottom:12px;padding:12px 14px;border:1px solid #e5e7eb;border-radius:12px;font-size:16px}
        button{width:100%;padding:13px;border:0;border-radius:12px;background:#4f46e5;color:#fff;font-size:16px;font-weight:600}
        #ok{margin-top:14px;color:#059669;min-height:1.2em}</style></head><body><main>
        <h1>\(String(localized: "欢迎回来", table: "Demo"))</h1><p>\(String(localized: "用邮箱登录 Atlas", table: "Demo"))</p>
        <input placeholder="\(String(localized: "邮箱", table: "Demo"))" value="me@example.com"><input placeholder="\(String(localized: "密码", table: "Demo"))" type="password" value="secret">
        <button onclick="document.getElementById('ok').textContent='\(String(localized: "登录成功（演示）", table: "Demo"))'">\(String(localized: "登录", table: "Demo"))</button><div id="ok"></div>
        </main></body></html>
        """ }

    static var review: String { String(localized: """
        # 登录页评审结论

        改动都在 `login/` 下，**没有动接口**。

        ## 已处理
        - 错误提示从弹窗改成输入框下方的一行字
        - 密码框加了显示/隐藏

        ## 要你定
        1. 记住我默认勾选吗？
        2. 第三方登录放在页面底部还是顶部？

        | 项 | 之前 | 现在 |
        |:---|---:|---:|
        | 首屏可点元素 | 9 | 5 |
        | 登录成功率（内测） | 91% | 94% |

        ### 改了哪里

        ```swift
        errorLine.text = message  // 不再弹窗
        ```
        """, table: "Demo") }

    static let loginDiff = """
        diff --git a/login/LoginView.swift b/login/LoginView.swift
        index 3f1c2aa..8b0d913 100644
        --- a/login/LoginView.swift
        +++ b/login/LoginView.swift
        @@ -18,11 +18,10 @@ struct LoginView: View {
             @State private var email = ""
             @State private var password = ""
        -    @State private var showsError = false
        +    @State private var error: String?
         
             var body: some View {
                 VStack(spacing: 12) {
                     TextField("Email", text: $email)
        -            SecureField("Password", text: $password)
        -        }
        -        .alert("Wrong password", isPresented: $showsError) {}
        +            PasswordField(text: $password, revealable: true)
        +            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        +        }
             }
         }
        diff --git a/login/PasswordField.swift b/login/PasswordField.swift
        new file mode 100644
        --- /dev/null
        +++ b/login/PasswordField.swift
        @@ -0,0 +1,6 @@
        +struct PasswordField: View {
        +    @Binding var text: String
        +    var revealable = false
        +    @State private var revealed = false
        +    var body: some View { revealed ? AnyView(TextField("", text: $text)) : AnyView(SecureField("", text: $text)) }
        +}
        """

    static func screenshotMarkup(_ store: CueStore) throws -> String? {
        try screenshotPNG().map { CueFormat.imageMarkup(key: try store.files.store($0)) }
    }

    static func screenshotPNG() -> Data? {
        let view = ZStack {
            LinearGradient(colors: [Color(red: 0.93, green: 0.95, blue: 1), Color(red: 0.99, green: 0.95, blue: 0.97)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 12) {
                Text("欢迎回来", tableName: "Demo").font(.system(size: 26, weight: .bold))
                Text("用邮箱登录 Atlas", tableName: "Demo").foregroundStyle(.gray)
                RoundedRectangle(cornerRadius: Radius.block).stroke(.gray.opacity(0.3)).frame(height: 44).overlay(alignment: .leading) { Text("me@example.com").padding(.leading, 14) }
                RoundedRectangle(cornerRadius: Radius.block).stroke(.gray.opacity(0.3)).frame(height: 44).overlay(alignment: .leading) { Text("••••••").padding(.leading, 14) }
                RoundedRectangle(cornerRadius: Radius.block).fill(Color(red: 0.31, green: 0.27, blue: 0.9)).frame(height: 46).overlay { Text("登录", tableName: "Demo").foregroundStyle(.white).bold() }
            }
            .padding(28).frame(width: 320).background(.white, in: RoundedRectangle(cornerRadius: Radius.sheet))
        }
        .frame(width: 390, height: 640)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage.map { DemoLibrary.encode($0) }
    }

    static func swatchPNG(width: CGFloat, height: CGFloat, hue: Double) -> Data? {
        let label = Text(verbatim: "\(Int(width))×\(Int(height))").font(.system(size: min(width, height) / 3, weight: .bold)).foregroundStyle(.white)
        return ImageRenderer(content: Color(hue: hue, saturation: 0.6, brightness: 0.8).frame(width: width, height: height).overlay { label }).cgImage.map { DemoLibrary.encode($0) }
    }
}

extension ChatMessage.Tools {
    fileprivate var steppedItems: [Int] { items.indices.filter { items[$0].kind != .said } }

    func timed(_ took: [TimeInterval]) -> Self {
        var tools = self, clock = Date.now.addingTimeInterval(-took.reduce(0, +))
        for (index, took) in zip(steppedItems, took) {
            (tools.items[index].at, tools.items[index].took) = (clock, took)
            clock += took
        }
        return tools
    }

    func running(_ kind: Kind, _ target: String, since: Date) -> Self {
        var tools = self, step = Item(kind: kind, target: target)
        step.at = since
        tools.record(step)
        return tools
    }
}
#endif
