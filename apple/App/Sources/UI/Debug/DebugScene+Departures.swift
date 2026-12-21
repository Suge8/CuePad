#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    /// `-CuePadDepartures YES`（配 `-CuePadDemo YES`）：演示库里再摆出任务与会话的三种卡，三端看各处的名字、行数与等你的个数：
    /// - resume：它那件事归档之后，他不带卡又对它说了一句，它自成一件事（说话的这台同次建的空任务，名字用会话标题）；它停下来问你，进等你。
    /// - sketch：宿主给它补的那件没写字的任务被删了，回收站里列着，名字用会话标题。
    /// - poster：宿主补的空任务被后挂上的有名任务「海报换成横版」盖住，只出有名的那一张。
    /// 会话的宿主是 demo-mini，它的执行器（`relayExecutor`）把话回成已送到，所以要在它起来之后摆。
    static func seedDepartures(_ store: CueStore, services: AppServices, projects: [Project]) async throws {
        guard args.departures else { return }
        let recorder = demoRecorder(store, host: "demo-mini")
        let career = projects.first { $0.name == "Career" }?.id ?? Project.defaultID
        let cuepad = projects.first { $0.name == "CuePad" }?.id ?? Project.defaultID
        for (id, project) in [("resume", career), ("sketch", cuepad), ("poster", cuepad)] {
            _ = try await recorder.update(sessionID: id, state: .settled, title: id, directory: id, projectID: project)
        }
        let resume = try await store.createTask(String(localized: "简历压成一页", table: "Demo"), in: career)
        try await store.bindSession("resume", to: resume.id)
        try await settleDemoHosts(services)

        if let sketch = try await store.sessionOwners(["sketch"])["sketch"]?.task { _ = try await store.trashCard(sketch.id) }
        let poster = try await store.createTask(String(localized: "海报换成横版", table: "Demo"), in: cuepad)
        try await store.bindSession("poster", to: poster.id)
        _ = try await store.archive(resume.id)
        // 说话要晚于归档才算"离开之后又说"（库里的钟取整到毫秒）
        await Task.wait(for: .milliseconds(5))
        let said = try await store.requestDelivery(
            String(localized: "再加一段开源经历", table: "Demo"), to: SendTarget(kind: .piSession, name: "resume", ref: "resume"), on: "demo-mini")
        for _ in 0..<50 {
            guard try await store.deliveryRequest(said.id)?.isOpen != false else { break }
            await Task.wait(for: .milliseconds(100))
        }
        _ = try await recorder.update(
            sessionID: "resume", state: .waitingForUser,
            question: Question(promptID: "demo-resume", kind: .confirm, text: String(localized: "开源经历放在项目经历前面吗？", table: "Demo")))
        try await settleDemoHosts(services)
    }
}
#endif
