#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import CueText
import Foundation
import Testing
@testable import CuePad

extension CueHostTests.Rig {
    /// 做完的每一轮，加上正在做的那一轮（出错的那一轮先交出、再退班，中间那一下两边都有它；轮号各值班不重）。
    var rounds: [CueRound] {
        let done = finished.rounds
        guard let turn = services.cue.keeper?.snapshot.turn, !done.contains(where: { $0.id == turn.id }) else { return done }
        return done + [turn]
    }

    func working(_ title: String, _ rest: String) async throws -> Working {
        let project = try #require(try await store.projects().first { $0.name == "演示" })
        let first = "\(title)\n\(rest)"
        let task = try await store.createTask(first, in: project.id)
        let request = try await store.startLeaf(task.id, host: services.hostID, cue: true)
        #expect(try await store.outcome(of: request).status == .known(.succeeded))
        let started = try await eventually(store, { try $0.card(task.id) }) { $0?.piSessionID != nil }
        let id = try #require(started?.piSessionID)
        let session = try #require(app.host.extensions[id])
        session.setState(["kind": "thinking"])
        let ack = session.onCommand
        session.onCommand = { [weak session] connection, command in
            if command["t"] as? String == "answer" {
                session?.sendInfo(["question": NSNull()])
                session?.setState(["kind": "thinking"])
            }
            return ack(connection, command)
        }
        session.sendInfo(["name": title])
        let file = try #require(app.host.sessionFiles[id])
        try await read(first, in: id)
        try await eventually("会话在干活写进库") { try await self.store.sessions(matching: id).first?.state.isWorking == true }
        return Working(task: task, session: session, file: file)
    }

    func read(_ text: String, in sessionID: String) async throws {
        try await eventually("「\(text.prefix(20))」读进库") {
            try await self.store.chatMessages(of: sessionID).last { $0.role == .known(.user) }?.text == text
        }
    }

    func spoke(_ said: String, in sessionID: String) async throws {
        try app.host.sessionFiles[sessionID]!.spoke(said)
        let shown = said.trimmingCharacters(in: .whitespacesAndNewlines)
        try await eventually("「\(said.prefix(20))」读进这一轮的经过") {
            try await self.store.sessions(matching: sessionID).first?.pendingTools?.lastSaid?.target == shown
        }
    }

    /// 会话把这几份摆给他看：写在它说的一段话里
    @MainActor func shots(_ files: [(name: String, title: String)], from work: Working, drawing: @MainActor (String) throws -> Data = mockShot) async throws {
        try await show(files.map { ($0.title, $0.name, try drawing($0.name)) }, in: work.id)
    }

    func show(_ files: [(title: String, name: String, data: Data)], in sessionID: String) async throws {
        let shown = try files.map { title, name, data in
            let file = app.directory.appending(path: name)
            try data.write(to: file)
            return "![\(title)](\(file.path))"
        }
        try await spoke(shown.joined(separator: "\n"), in: sessionID)
    }

    func settle(_ work: Working, reply text: String) async throws {
        work.session.setState(["kind": "idle"])
        try await answered(work.id, reply: text)
    }

    func settleReworked(_ work: Working, rounds: [(handed: String, cue: String)], reply text: String) async throws {
        var at = Date.now - Double(rounds.count) * 300
        for round in rounds {
            let delivery = UUID()
            try await store.recordSend(
                round.cue, to: SendTarget(kind: .piSession, name: work.task.heading, ref: work.id), card: work.task.id, delivery: delivery, origin: .known(.cue))
            try work.file.reply(round.handed, at: at)
            try work.file.user(round.cue, delivery: delivery.uuidString, at: at + 60)
            at += 300
        }
        try await settle(work, reply: text)
    }

    func settleCueTurn(_ work: Working, his: String, ago: TimeInterval, cue: String, reply text: String) async throws {
        let delivery = UUID()
        try await store.recordSend(cue, to: SendTarget(kind: .piSession, name: work.task.heading, ref: work.id), card: work.task.id, delivery: delivery, origin: .known(.cue))
        try work.file.reply("重置邮件发出去了，测试在补。", at: .now - ago - 60)
        try work.file.user(his, at: .now - ago)
        try work.file.reply("接口与邮件都好了，在补测试。", at: .now - ago + 60)
        try work.file.user(cue, delivery: delivery.uuidString, at: .now - 120)
        work.session.setState(["kind": "idle"])
        try await answered(work.id, reply: text)
    }

    func ask(_ work: Working, said: String, question: String, options: [String]) async throws {
        try await spoke(said, in: work.id)
        work.session.sendInfo(["question": ["id": "p1", "kind": "select", "text": question, "options": options]])
        work.session.setState(["kind": "waiting_user", "title": question])
    }
}

func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }

func sentences(_ text: String) -> Int {
    text.split { "。！？!?\n".contains($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
}

func reportsConfig(_ text: String) -> Bool {
    text.lowercased().contains(/强度|模型|\b(low|medium|high|xhigh|max|sonnet|opus|haiku|fable|gpt)\b/)
}
#endif
