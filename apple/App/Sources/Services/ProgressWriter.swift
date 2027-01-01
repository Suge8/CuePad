#if os(macOS)
import CueBridge
import CueStore
import CueText
import Foundation
import OSLog

/// 在跑的会话做到哪了（`SessionState.progress`）：一轮忙满一分钟写第一句，之后还有动静时隔 `ProgressPreference.pace` 写一句，材料没变就不写。
/// 有动静就排一次、到点写那时的样子，不在有动静的那一刻看到没到点：跑一条十分钟的命令时中间没有动静。
/// 请小会话写（`LineWriter`）；关掉了、没写成的那一次，写 AI 最近说的那句。
@MainActor
final class ProgressWriter {
    private static let log = Logger(subsystem: AppIdentity.id, category: "session-progress")
    private static let first: Duration = .seconds(60)

    private struct Queued {
        let began: Date
        let wait: Task<Void, Never>
    }

    private struct Asked {
        let began: Date
        let at: Date
        let material: String
        let asksModel: Bool
    }

    private let bridge: Bridge
    private let store: CueStore
    private let settings: AppSettings
    private let lines: LineWriter
    /// 每条会话排着的、上一次写的；`began` 是那一轮的 `busySince`
    private var queued: [String: Queued] = [:]
    private var asked: [String: Asked] = [:]

    init(bridge: Bridge, store: CueStore, settings: AppSettings, lines: LineWriter) {
        self.bridge = bridge
        self.store = store
        self.settings = settings
        self.lines = lines
        Task { [weak self] in
            for await _ in Observations({ settings.progress.pace }) {
                guard let self else { return }
                requeue()
            }
        }
    }

    func consider(_ session: CueBridge.Session) {
        guard queued[session.sessionID]?.began != session.busySince else { return }
        queue(session)
    }

    /// 换了写法或间隔：在跑的都按新的重新排，换了写法的马上换
    private func requeue() {
        for session in bridge.sessions { queue(session) }
    }

    private func queue(_ session: CueBridge.Session) {
        guard session.state.isWorking, let began = session.busySince else { return }
        let id = session.id, sessionID = session.sessionID, pace = settings.progress.pace
        queued[sessionID]?.wait.cancel()
        let due = if let last = asked[sessionID], last.began == began { last.asksModel == pace.asksModel ? last.at + pace.interval.seconds : last.at } else { began + Self.first.seconds }
        queued[sessionID] = Queued(began: began, wait: Task { [weak self, timing = store.timing] in
            guard (try? await timing.sleepUntil(due)) != nil, !Task.isCancelled, let self else { return }
            queued[sessionID] = nil
            await write(id, sessionID: sessionID, began: began)
        })
    }

    private func write(_ id: CueBridge.Session.ID, sessionID: String, began: Date) async {
        do {
            guard let session = try await store.sessionWithProcess(sessionID), session.state.isWorking, session.calledBy == nil,
                  let material = OneLiner.material(session, language: AppLanguage.name) else { return }
            let last = asked[sessionID].flatMap { $0.began == began ? $0 : nil }
            let asksModel = settings.progress.asksModel
            asked[sessionID] = Asked(began: began, at: store.timing.now(), material: material, asksModel: asksModel)
            // 应用重开前写过这一轮：记不得是几时写的，当刚写过
            guard session.progress == nil || last.map({ $0.material != material || $0.asksModel != asksModel }) == true else { return }
            guard let line = await line(from: material, in: id) ?? said(in: session), settings.progress.asksModel == asksModel else { return }
            try await store.writeProgress(line, of: sessionID, began: began)
        } catch {
            Self.log.error("没记下会话做到哪了：\(String(describing: error))")
        }
    }

    private func line(from material: String, in id: CueBridge.Session.ID) async -> String? {
        guard settings.progress.asksModel, let session = bridge.session(id: id) else { return nil }
        do { return try await lines.write(.progress, from: material, for: session) } catch {
            Self.log.notice("没写成做到哪了，改用 AI 最近说的那句：\(String(describing: error))")
            return nil
        }
    }

    private func said(in session: SessionState) -> String? {
        session.pendingTools?.items.last { $0.kind == .said }.flatMap { MarkdownBlock.firstSentence($0.target) }
    }
}
#endif
