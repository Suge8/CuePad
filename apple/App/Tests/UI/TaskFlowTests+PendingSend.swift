#if os(macOS)
import CueTestSupport
import Foundation
import Testing
@testable import CuePad
@testable import CueStore

extension TaskFlowTests {
    @Test(arguments: ["done", "archive", "trash"], ["succeeded", "failed", "withdrawn", "remote"])
    func 在途发送释放后_已收尾任务的自建会话自动结束(action: String, outcome: String) async throws {
        let workspace = Workspace(services: rig.services)
        try await rig.offersPi()
        let task = try await workspace.createTask("准备发布", in: Project.defaultID)
        workspace.handOff(task.id, to: .fresh)
        let launch = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil })
        let ext = try await rig.host.connect("pending-send", cwd: rig.directory.path, launchToken: launch.launch?.token)
        defer { ext.close(bye: "quit") }
        let accept = ext.onCommand
        ext.onCommand = { [weak ext] _, command in
            if command["t"] as? String == "send" { return nil }
            if command["t"] as? String == "end" { ext?.closeAfterReply(bye: "quit") }
            return ["ok": true]
        }
        let recorder = try await rig.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: ext.sessionID, state: .settled, launchToken: launch.launch?.token, hosted: true)
        try await store.deleteDelivery(launch.id)
        let target = SendTarget(kind: .piSession, name: "发布", ref: ext.sessionID)
        await workspace.speak("核对发布", to: .session(target, host: TestApp.hostID, mode: .send, card: task.id)).value
        let request = try #require(try await store.deliveryRequests().first { $0.mode == .known(.send) })
        await workspace.speak("另一个问题", to: .session(target, host: TestApp.hostID, mode: .send, card: nil)).value
        let other = try #require(try await store.deliveryRequests().first { $0.content == "另一个问题" })
        switch action {
        case "archive": try await workspace.archive(task.id)
        case "trash": try await workspace.trash(task.id)
        default: try await workspace.complete(task.id)
        }
        #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty)
        workspace.remove(.request(other))
        try await eventually("撤回其中一条在途消息") { try await store.deliveryRequest(other.id) == nil }
        #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty)
        switch outcome {
        case "withdrawn":
            workspace.remove(.request(request))
            try await eventually("撤回最后一条在途消息") { try await store.deliveryRequest(request.id) == nil }
        case "remote":
            var row = try #require(try await store.syncRow(recordName: request.id.uuidString.lowercased()))
            row.fields["status"] = .text("succeeded")
            row.fields["modifiedAt"] = .int(row.modifiedAt + 1_000)
            #expect(try await store.applyRemote([.save(row, systemFields: Data())]).isEmpty)
            #expect(try await store.applyRemote([.save(row, systemFields: Data())]).isEmpty)
        default:
            try await rig.services.executor.start()
            try await eventually("发送已交出，尚未收到回执") { ext.messages.count == 1 }
            let command = try #require(ext.commands.first { $0.json["t"] as? String == "send" })
            let id = try #require(command.json["id"] as? String)
            if outcome == "succeeded" { _ = accept(command.connection, command.json) }
            ext.sendRaw("{\"t\":\"ack\",\"id\":\"\(id)\",\"ok\":\(outcome == "succeeded"),\"error\":\"no_auth\"}")
            try await eventually("最后一条发送得到明确结果") { try await store.deliveryRequest(request.id)?.status == .known(outcome == "succeeded" ? .succeeded : .failed) }
            if outcome == "succeeded" {
                #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "刚送到、会话还没开工：等它答完")
                await rig.services.executor.beginStop()()
                try await recorder.update(sessionID: ext.sessionID, state: .thinking)
                try await recorder.update(sessionID: ext.sessionID, state: .settled)
            }
        }
        let end = try #require(try await store.deliveryRequests().first { $0.mode == .known(.end) && $0.target.ref == ext.sessionID })
        try await rig.services.executor.start()
        try await eventually("任务的自建会话实际结束") { try await store.deliveryRequest(end.id)?.status == .known(.succeeded) }
        #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.count == 1)
        await rig.services.executor.beginStop()()
    }

    /// 做完的：重开它。删掉、归档、项目进回收站的：之后他又说的这句让会话自成一件事（说话时建一件），答完不休眠。
    @Test(arguments: ["done", "archive", "trash", "project"])
    func 任务收尾后再对它的会话说话_送达后会话留着(action: String) async throws {
        let workspace = Workspace(services: rig.services)
        try await rig.offersPi()
        let project = try await store.createProject(name: "发布", color: "#000000")
        let task = try await workspace.createTask("准备发布", in: project.id)
        workspace.handOff(task.id, to: .fresh)
        let launch = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil })
        let ext = try await rig.host.connect("resumed", cwd: rig.directory.path, launchToken: launch.launch?.token)
        defer { ext.close(bye: "quit") }
        let recorder = try await rig.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: ext.sessionID, state: .settled, launchToken: launch.launch?.token, hosted: true)
        try await store.deleteDelivery(launch.id)
        switch action {
        case "archive": try await workspace.archive(task.id)
        case "trash": try await workspace.trash(task.id)
        case "project": try await store.trashProject(project.id)
        default: try await workspace.complete(task.id)
        }
        let end = try #require(try await store.deliveryRequests().first { $0.mode == .known(.end) })
        try await store.deleteDelivery(end.id)
        try await Task.sleep(for: .milliseconds(5))
        let target = SendTarget(kind: .piSession, name: "发布", ref: ext.sessionID)
        await workspace.speak("再改一处", to: .session(target, host: TestApp.hostID, mode: .send, card: nil)).value
        let request = try #require(try await store.deliveryRequests().first { $0.mode == .known(.send) })
        try await rig.services.executor.start()
        try await eventually("送达") { try await store.deliveryRequest(request.id)?.status == .known(.succeeded) }
        #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty)
        if action == "done" {
            #expect(try await store.card(task.id)?.status == .inProgress)
            try await store.moveCard(task.id, to: .top(project: Project.defaultID), after: nil)
            #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty)
        } else {
            await rig.services.executor.beginStop()()
            try await recorder.update(sessionID: ext.sessionID, state: .thinking)
            #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "答这句话的这一轮在跑")
            try await recorder.update(sessionID: ext.sessionID, state: .settled)
            #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "事收起之后他又说了话：它自成一件事，答完不休眠")
            #expect(try await store.sessionOwners([ext.sessionID])[ext.sessionID]?.task.body.isEmpty == true, "挂着说话时建的那件")
        }
        await rig.services.executor.beginStop()()
    }

    /// 上一条的另一种先后：话是在事收起之前写下的、之后才送到。这一轮是事还在时开的，跑完就随任务休眠。
    @Test(arguments: ["archive", "trash", "project"])
    func 事收起之前写下的话_之后才送到_这一轮跑完就休眠(action: String) async throws {
        let workspace = Workspace(services: rig.services)
        try await rig.offersPi()
        let project = try await store.createProject(name: "发布", color: "#000000")
        let task = try await workspace.createTask("准备发布", in: project.id)
        workspace.handOff(task.id, to: .fresh)
        let launch = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil })
        let ext = try await rig.host.connect("resumed", cwd: rig.directory.path, launchToken: launch.launch?.token)
        defer { ext.close(bye: "quit") }
        let recorder = try await rig.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: ext.sessionID, state: .settled, launchToken: launch.launch?.token, hosted: true)
        try await store.deleteDelivery(launch.id)
        let target = SendTarget(kind: .piSession, name: "发布", ref: ext.sessionID)
        await workspace.speak("再改一处", to: .session(target, host: TestApp.hostID, mode: .send, card: nil)).value
        let request = try #require(try await store.deliveryRequests().first { $0.mode == .known(.send) })
        try await Task.sleep(for: .milliseconds(5))
        switch action {
        case "archive": try await workspace.archive(task.id)
        case "trash": try await workspace.trash(task.id)
        default: try await store.trashProject(project.id)
        }
        #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "有话在路上：先不动")
        try await rig.services.executor.start()
        try await eventually("送达") { try await store.deliveryRequest(request.id)?.status == .known(.succeeded) }
        await rig.services.executor.beginStop()()
        try await recorder.update(sessionID: ext.sessionID, state: .thinking)
        try await recorder.update(sessionID: ext.sessionID, state: .settled)
        #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.count == 1, "这一轮跑完：随任务休眠")
        #expect(try await store.sessionOwners([ext.sessionID])[ext.sessionID] == nil, "不建、不补")
    }

    @Test(arguments: ["promote", "borrow"])
    func 你恢复使用的会话_那件已交给别的会话后你又对它说话_它自成一件事_借给的那件你点完成才休眠(path: String) async throws {
        let workspace = Workspace(services: rig.services)
        try await rig.offersPi()
        let parent = try await workspace.createTask("准备发布", in: Project.defaultID)
        let step = try await store.createTask("改版本号", under: parent.id)
        let other = try await workspace.createTask("写更新说明", in: Project.defaultID)
        workspace.handOff(step.id, to: .fresh)
        let launch = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil })
        let ext = try await rig.host.connect("restored", cwd: rig.directory.path, launchToken: launch.launch?.token)
        defer { ext.close(bye: "quit") }
        let recorder = try await rig.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: ext.sessionID, state: .settled, launchToken: launch.launch?.token, hosted: true)
        try await store.deleteDelivery(launch.id)
        try await workspace.complete(step.id)
        try await store.deleteDelivery(try #require(try await store.deliveryRequests().first { $0.mode == .known(.end) }).id)
        try await recorder.update(sessionID: "s2", state: .settled, hosted: true)
        try await store.bindSession("s2", to: step.id)
        try await workspace.complete(step.id)
        await workspace.speak("再改一处", to: .session(SendTarget(kind: .piSession, name: "发布", ref: ext.sessionID), host: TestApp.hostID, mode: .send, card: nil)).value
        let request = try #require(try await store.deliveryRequests().first { $0.mode == .known(.send) })
        try await rig.services.executor.start()
        try await eventually("送达") { try await store.deliveryRequest(request.id)?.status == .known(.succeeded) }
        try await recorder.update(sessionID: ext.sessionID, state: .thinking)
        try await recorder.update(sessionID: ext.sessionID, state: .settled)
        #expect(try await store.card(step.id)?.status == .done)
        if path == "promote" {
            try await workspace.trash(parent.id)
            #expect(try await store.card(step.id)?.parentID == nil)
        } else {
            try await store.bindSession(ext.sessionID, to: other.id)
            try await workspace.complete(other.id)
        }
        let ends = try await store.deliveryRequests().filter { $0.mode == .known(.end) && $0.target.ref == ext.sessionID }
        if path == "promote" {
            #expect(ends.isEmpty, "它的那件交给 s2 之后他又对它说话：它自成一件事，挂着说话时建的那件，答完不休眠")
            #expect(try await store.sessionOwners([ext.sessionID])[ext.sessionID]?.task.body.isEmpty == true)
        } else {
            #expect(ends.count == 1, "并进来的那件做完，会话随之休眠")
        }
        await rig.services.executor.beginStop()()
    }

    @Test func 完成前确认_说会话会休眠_还有话正送进去的说不会() async throws {
        let workspace = Workspace(services: rig.services)
        let following = Task { await workspace.follow() }
        defer { following.cancel() }
        try await rig.offersPi()
        let task = try await workspace.createTask("准备发布", in: Project.defaultID)
        let other = try await workspace.createTask("写更新说明", in: Project.defaultID)
        workspace.handOff(task.id, to: .fresh)
        let launch = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil })
        let ext = try await rig.host.connect("asked", cwd: rig.directory.path, launchToken: launch.launch?.token)
        defer { ext.close(bye: "quit") }
        let recorder = try await rig.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: ext.sessionID, state: .settled, launchToken: launch.launch?.token, hosted: true)
        try await store.deleteDelivery(launch.id)
        ext.setState(["kind": "thinking"])
        func asked(_ id: UUID) async throws -> (session: SessionState, sleeps: Bool)? {
            try await eventually("在做") { workspace.services.sessionFeed.session(on: id).map { workspace.pulse(of: $0).shown?.agentBusy == true } ?? false }
            try await workspace.confirmComplete(id)
            defer { workspace.sessionAsk = nil }
            guard case .complete(.agent(let busy, let sleeps), _, _) = workspace.sessionAsk else { return nil }
            return (busy, sleeps)
        }
        #expect(try await asked(task.id)?.sleeps == true)

        try await workspace.complete(task.id)
        try await store.deleteDelivery(try #require(try await store.deliveryRequests().first { $0.mode == .known(.end) }).id)
        try await recorder.update(sessionID: "s2", state: .settled, hosted: true)
        try await store.bindSession("s2", to: task.id)
        await workspace.speak("再改一处", to: .session(SendTarget(kind: .piSession, name: "发布", ref: ext.sessionID), host: TestApp.hostID, mode: .send, card: nil)).value
        try await store.bindSession(ext.sessionID, to: other.id)
        let borrowed = try #require(try await asked(other.id))
        #expect(borrowed.session.sessionID == ext.sessionID && !borrowed.sleeps, "刚说的那句还没送到")
    }
}
#endif
