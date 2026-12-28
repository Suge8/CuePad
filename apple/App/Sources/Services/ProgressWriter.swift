#if os(macOS)
import CueBridge
import CueStore
import CueText
import Foundation
import OSLog

/// 在跑的会话做到哪了（`SessionState.progress`）：一轮忙满一分钟写第一句，之后还有动静时最多每五分钟写一句。
/// 有动静就排一次、到点写那时的样子，不在有动静的那一刻看到没到点：跑一条十分钟的命令时中间没有动静。
/// 由会话自己的进程找同一家便宜的模型写；写不了的那几家、没写成的那一次，写 AI 最近说的那句。
@MainActor
final class ProgressWriter {
    private static let log = Logger(subsystem: AppIdentity.id, category: "session-progress")
    private static let first: Duration = .seconds(60)
    private static let again: Duration = .seconds(5 * 60)

    private let bridge: Bridge
    private let store: CueStore
    /// 每条会话排着的、上一次写的各是哪一轮（那一轮的 `busySince`）
    private var queued: [String: Date] = [:]
    private var asked: [String: (began: Date, at: Date)] = [:]

    init(bridge: Bridge, store: CueStore) {
        self.bridge = bridge
        self.store = store
    }

    func consider(_ session: CueBridge.Session) {
        let sessionID = session.sessionID
        guard session.state.isWorking, let began = session.busySince, queued[sessionID] != began else { return }
        queued[sessionID] = began
        let due = if let last = asked[sessionID], last.began == began { last.at + Self.again.seconds } else { began + Self.first.seconds }
        Task {
            try? await store.timing.sleepUntil(due)
            guard queued[sessionID] == began else { return }
            queued[sessionID] = nil
            await write(session.id, sessionID: sessionID, began: began)
        }
    }

    private func write(_ id: CueBridge.Session.ID, sessionID: String, began: Date) async {
        do {
            guard let session = try await store.sessionState(sessionID), session.state.isWorking, session.calledBy == nil,
                  let material = OneLiner.material(session, language: AppLanguage.name) else { return }
            // 应用重开前写过这一轮：记不得是几时写的，当刚写过
            let written = asked[sessionID]?.began != began && session.progress != nil
            asked[sessionID] = (began, store.timing.now())
            guard !written else { return }
            guard let line = await line(from: material, in: id) ?? said(in: session) else { return }
            try await store.writeProgress(line, of: sessionID, began: began)
        } catch {
            Self.log.error("没记下会话做到哪了：\(String(describing: error))")
        }
    }

    private func line(from material: String, in id: CueBridge.Session.ID) async -> String? {
        guard bridge.writesLines(id) else { return nil }
        do { return try await bridge.write(.progress, from: material, in: id) } catch {
            Self.log.notice("没写成做到哪了，改用 AI 最近说的那句：\(String(describing: error))")
            return nil
        }
    }

    private func said(in session: SessionState) -> String? {
        session.pendingTools?.items.last { $0.kind == .said }.flatMap { MarkdownBlock.firstSentence($0.target) }
    }
}
#endif
