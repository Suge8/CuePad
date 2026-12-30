#if os(macOS)
import CueStore
import Foundation
import OSLog

extension OpenCodeRuntime {
    static func path(_ sessionID: String) -> String { "opencode:\(sessionID)" }

    public func restoreTranscript(of session: IndexedSession) async throws {
        if try await store.hostedSessionIDs(of: .opencode, host: hostID).contains(session.id) { _ = try await ensureService() }
        guard sessions[session.id] != nil else { throw BridgeError.unknownSession(session.id) }
        enqueueIngest(session.id, urgent: true)
    }

    public func stepDetail(_ calls: [String], of session: IndexedSession) async throws -> ToolCallDetail {
        let client = try await ensureService().client
        var pages = Data(), cursor: String?
        repeat {
            let from = cursor.map { "cursor=" + OpenCodeClient.escaped($0) } ?? "order=asc"
            let page = try await client.call("GET", "/api/session/\(session.id)/message?limit=100&\(from)")
            pages.append(page)
            pages.append(0x0A)
            let read = try JSONDecoder().decode(OpenCodePage<Skipped>.self, from: page)
            cursor = read.data.isEmpty ? nil : read.cursor?.next
        } while cursor != nil
        return ToolCallDetail.read(pages, calls: calls)
    }

    private struct Skipped: Decodable, Sendable {}

    func backfill(_ infos: [OpenCodeSessionInfo], gone: Set<String>, _ connection: Connection) async {
        do {
            let stored = Dictionary(
                try await store.indexedSessions().filter { $0.agent == .opencode }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let broken = try await store.brokenTranscripts(of: .opencode)
            guard self.connection === connection else { return }
            var summaries: [SessionUpsert] = []
            let window = Date().addingTimeInterval(-transcriptWindow)
            for info in infos {
                let recent = info.updatedAt > window
                if let indexed = stored[info.id], abs(indexed.lastActivityAt.timeIntervalSince(info.updatedAt)) < 0.001, !(recent && broken.contains(info.id)) { continue }
                if recent {
                    enqueueIngest(info.id, urgent: false)
                } else {
                    summaries.append(SessionUpsert(session: indexed(info, firstMessage: nil), checkpoint: nil, transcript: nil))
                }
            }
            if !summaries.isEmpty { _ = try await store.upsertSessions(summaries, host: hostID) }
            guard self.connection === connection else { return }
            await dropIndex(gone)
        } catch {
            Self.log.error("OpenCode 会话索引回填失败：\(String(describing: error), privacy: .public)")
        }
    }

    private func indexed(_ info: OpenCodeSessionInfo, firstMessage: String?) -> IndexedSession {
        IndexedSession(
            id: info.id, path: Self.path(info.id), cwd: info.location.directory,
            title: SessionName.display(name: info.title, firstMessage: firstMessage),
            lastActivityAt: info.updatedAt, agent: .opencode)
    }

    func dropIndex(_ gone: Set<String>) async {
        do {
            let kept = try await store.indexedSessions().filter { $0.agent == .opencode && !gone.contains($0.id) }.map(\.path)
            try await store.retainSessions(paths: Set(kept), agent: .opencode, host: hostID)
        } catch {
            Self.log.error("OpenCode 会话索引对账失败：\(String(describing: error), privacy: .public)")
        }
    }

    func enqueueIngest(_ sessionID: String, urgent: Bool) {
        guard sessions[sessionID] != nil else { return }
        if let index = ingestQueue.firstIndex(of: sessionID) {
            guard urgent else { return }
            ingestQueue.remove(at: index)
        }
        if urgent { ingestQueue.insert(sessionID, at: 0) } else { ingestQueue.append(sessionID) }
        guard ingesting == nil else { return }
        ingesting = Task { [weak self] in
            while let self, !Task.isCancelled, !self.ingestQueue.isEmpty {
                let next = self.ingestQueue.removeFirst()
                await self.ingest(next)
            }
            if !Task.isCancelled { self?.ingesting = nil }
        }
    }

    func checkpoint(of sessionID: String) async throws -> OpenCodeHistory.Checkpoint? {
        if let checkpoint = checkpoints[sessionID] { return checkpoint }
        return try await store.checkpoint(of: sessionID).flatMap { try? JSONDecoder().decode(OpenCodeHistory.Checkpoint.self, from: $0) }
    }

    private func ingest(_ sessionID: String) async {
        guard let connection else { return }
        do {
            let info = try await connection.client.get(OpenCodeData<OpenCodeSessionInfo>.self, "/api/session/\(sessionID)").data
            let from = try await store.isTranscribed(sessionID) ? checkpoint(of: sessionID) : nil
            let (next, transcript) = try await OpenCodeHistory.read(connection.client, info, from: from, files: store.files)
            guard self.connection === connection, sessions[sessionID] != nil else { return }
            let broken = try await store.upsertSessions(
                [SessionUpsert(
                    session: indexed(info, firstMessage: next.history.firstMessage), checkpoint: try JSONEncoder().encode(next),
                    transcript: transcript, whole: from == nil)],
                host: hostID)
            guard broken.isEmpty else { return enqueueIngest(sessionID, urgent: true) }
            try await store.recordTokens([TokenFile(path: Self.path(sessionID), agent: .opencode, days: next.tokens, whole: true)], host: hostID)
            guard self.connection === connection else { return }
            checkpoints[sessionID] = next
            if sessions[sessionID]?.firstMessage == nil, let first = next.history.firstMessage {
                sessions[sessionID]?.firstMessage = first
                publish(sessionID)
            }
        } catch let error as OpenCodeAPIError where error.status == 404 {
            return
        } catch {
            Self.log.error("读 OpenCode 会话 \(sessionID, privacy: .public) 的对话失败：\(String(describing: error), privacy: .public)")
        }
    }
}
#endif
