#if os(macOS)
import CueBridge
import CueStore
import CueText
import Foundation
import OSLog

/// 在跑的会话做到哪了（`SessionState.progress`）：一轮忙满一分钟写第一句，之后还有动静时隔 `ProgressPreference.minutes` 写一句，材料没变就不写。
/// 有动静就排一次、到点写那时的样子，不在有动静的那一刻看到没到点：跑一条十分钟的命令时中间没有动静。
/// 由会话自己的进程请模型写；关掉了、写不了的那几家、没写成的那一次，写 AI 最近说的那句。
@MainActor
final class ProgressWriter {
    private static let log = Logger(subsystem: AppIdentity.id, category: "session-progress")
    private static let first: Duration = .seconds(60)

    private struct Queued {
        let session: CueBridge.Session.ID
        let began: Date
        let wait: Task<Void, Never>
    }

    private struct Asked {
        let began: Date
        let at: Date
        let material: String
    }

    private let bridge: Bridge
    private let store: CueStore
    private let settings: AppSettings
    /// 每条会话排着的、上一次写的；`began` 是那一轮的 `busySince`
    private var queued: [String: Queued] = [:]
    private var asked: [String: Asked] = [:]

    init(bridge: Bridge, store: CueStore, settings: AppSettings) {
        self.bridge = bridge
        self.store = store
        self.settings = settings
        Task { [weak self] in
            for await _ in Observations({ settings.progress.minutes }) {
                guard let self else { return }
                requeue()
            }
        }
    }

    func consider(_ session: CueBridge.Session) {
        guard session.state.isWorking, let began = session.busySince, queued[session.sessionID]?.began != began else { return }
        queue(session.id, sessionID: session.sessionID, began: began)
    }

    /// 改了间隔，排着的按新的重新算
    private func requeue() {
        for (sessionID, item) in queued { queue(item.session, sessionID: sessionID, began: item.began) }
    }

    private func queue(_ id: CueBridge.Session.ID, sessionID: String, began: Date) {
        queued[sessionID]?.wait.cancel()
        let due = if let last = asked[sessionID], last.began == began { last.at + Double(settings.progress.minutes * 60) } else { began + Self.first.seconds }
        queued[sessionID] = Queued(session: id, began: began, wait: Task {
            guard (try? await store.timing.sleepUntil(due)) != nil, !Task.isCancelled else { return }
            queued[sessionID] = nil
            await write(id, sessionID: sessionID, began: began)
        })
    }

    private func write(_ id: CueBridge.Session.ID, sessionID: String, began: Date) async {
        do {
            guard let session = try await store.sessionState(sessionID), session.state.isWorking, session.calledBy == nil,
                  let material = OneLiner.material(session, language: AppLanguage.name) else { return }
            let last = asked[sessionID].flatMap { $0.began == began ? $0 : nil }
            asked[sessionID] = Asked(began: began, at: store.timing.now(), material: material)
            // 应用重开前写过这一轮：记不得是几时写的，当刚写过
            guard session.progress == nil || last.map({ $0.material != material }) == true else { return }
            guard let line = await line(from: material, in: id) ?? said(in: session) else { return }
            try await store.writeProgress(line, of: sessionID, began: began)
        } catch {
            Self.log.error("没记下会话做到哪了：\(String(describing: error))")
        }
    }

    private func line(from material: String, in id: CueBridge.Session.ID) async -> String? {
        guard settings.progress.asksModel, bridge.writesLines(id), let agent = bridge.session(id: id)?.agent else { return nil }
        do { return try await bridge.write(.progress, from: material, by: settings.progress.writer(for: agent), in: id) } catch {
            Self.log.notice("没写成做到哪了，改用 AI 最近说的那句：\(String(describing: error))")
            return nil
        }
    }

    private func said(in session: SessionState) -> String? {
        session.pendingTools?.items.last { $0.kind == .said }.flatMap { MarkdownBlock.firstSentence($0.target) }
    }
}
#endif
