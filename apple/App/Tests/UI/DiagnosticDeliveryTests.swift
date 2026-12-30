import CloudKit
@testable import CueStore
@testable import CueSync
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct DiagnosticDeliveryTests {
    private func crash(day: Int) -> Data {
        Data(#"{"timeStampEnd": "2026-01-\#(String(format: "%02d", day)) 12:00:00", "crashDiagnostics": [{"diagnosticMetaData": {"exceptionType": 1, "signal": 11}}]}"#.utf8)
    }

    @Test func 手机的诊断与最近日志到Mac_只留最近十份_删掉的Mac上也删() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = phone.services!
        for side in [phone, mac] { side.services.startSync() }
        services.startDiagnostics()
        let inbox = DiagnosticInbox(directory: mac.directory.appending(path: "DeviceLogs"), sync: try #require(mac.services.sync as? CloudSync))
        let landed = {
            let folders = try FileManager.default.contentsOfDirectory(at: inbox.directory, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix(".") }
            return Set(try folders.flatMap { try FileManager.default.contentsOfDirectory(atPath: $0.path) })
        }
        let arrived = { try landed().filter { !$0.hasSuffix(".summary.json") } }

        services.diagnostics.record((1...12).map(crash))
        try await services.diagnostics.sendRecentLogs()

        let kept = services.diagnostics.archive.names()
        #expect(kept.count == DiagnosticArchive.keep)
        #expect(kept.first?.hasSuffix("-log.log") == true)
        #expect(!kept.contains { $0.hasPrefix("2026-01-03") })
        try await inbox.check()
        #expect(try arrived() == Set(kept))
        let summaries = try landed().filter { $0.hasSuffix(".summary.json") }
        #expect(summaries.count == kept.count - 1)
        let folder = try #require(FileManager.default.contentsOfDirectory(at: inbox.directory, includingPropertiesForKeys: nil).first { !$0.lastPathComponent.hasPrefix(".") })
        let summary = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: try #require(summaries.first)))) as? [[String: Any]]
        #expect(summary?.first?["title"] as? String == "崩溃 · EXC_BAD_ACCESS（SIGSEGV）")
        let log = try String(contentsOf: services.diagnostics.archive.url(try #require(kept.first)), encoding: .utf8)
        #expect(log.hasPrefix("# 最近日志 | CuePad "))

        services.diagnostics.record([crash(day: 20)])
        try await eventually("第 4 天那份在 Mac 上被删、第 20 天的到了") {
            try await inbox.check()
            let files = try arrived()
            return files.contains { $0.hasPrefix("2026-01-20") } && !files.contains { $0.hasPrefix("2026-01-04") }
        }
        #expect(try arrived() == Set(services.diagnostics.archive.names()))
        #expect(try landed().count(where: { $0.hasSuffix(".summary.json") }) == services.diagnostics.archive.names().count - 1)

        var note = FreezeNote(start: .now, seconds: nil, page: "cue", actions: [], version: "1", device: "iPhone18,1", os: "iOS 27")
        try services.diagnostics.archive.store(note)
        services.diagnostics.record([])
        let freeze = try #require(services.diagnostics.archive.names().first { $0.hasSuffix("-freeze.json") })
        let onMac = {
            try await inbox.check()
            let folder = try #require(FileManager.default.contentsOfDirectory(at: inbox.directory, includingPropertiesForKeys: nil).first { !$0.lastPathComponent.hasPrefix(".") })
            return try? JSONDecoder.diagnostics.decode(FreezeNote.File.self, from: Data(contentsOf: folder.appending(path: freeze))).cuepadFreeze
        }
        try await eventually("卡住记录到了 Mac") { try await onMac() != nil }
        note.seconds = 3
        let loaded = [LoadedImages.Image(name: "UIKitCore", uuid: "A", own: false, start: 0x1000, end: 0x2000),
                      LoadedImages.Image(name: "CuePad", uuid: "B", own: true, start: 0x10000, end: 0x20000)]
        for (after, stack): (Double, [UInt]) in [(1.0, [0x1010, 0x10100, 0x1020]), (2.0, [0x1080, 0x10100, 0x1020]), (4.0, [0x10200, 0x10100])] {
            note.add(stack: stack, after: after, loaded: loaded)
        }
        try services.diagnostics.archive.store(note)
        services.diagnostics.record([])
        try await eventually("Mac 上的卡住记录换成恢复后的") { try await onMac()?.seconds == 3 }
        let summaryOnMac = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: freeze + ".summary.json"))) as? [[String: Any]]
        let samples = try #require(summaryOnMac?.first?["samples"] as? [[String: Any]])
        #expect(samples.map { $0["after"] as? [Double] } == [[1, 2], [4]], "CuePad 自己的帧相同的两次并成一条")
        #expect(samples.map { ($0["frames"] as? [[String: Any]])?.map { $0["offset"] as? Int } } == [[0x100], [0x200, 0x100]], "只留 CuePad 的帧，记镜像内偏移")
        let exported = DiagnosticSummary.text(services.diagnostics.reports)
        #expect(exported.contains("主线程取样（CuePad 自己的帧）：") && exported.contains("    CuePad +0x200"))
    }

    @Test func 送诊断时断网_连上后不等新诊断_自己补送到Mac() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let clock = ManualTiming()
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing)
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = phone.services!
        for side in [phone, mac] { side.services.startSync() }
        let inbox = DiagnosticInbox(directory: mac.directory.appending(path: "DeviceLogs"), sync: try #require(mac.services.sync as? CloudSync))
        await cloud.setUploadsFail(true)
        services.startDiagnostics()

        services.diagnostics.record([crash(day: 5)])
        try await clock.waitForSleeper()
        try await inbox.check()
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.directory.path).filter { !$0.hasPrefix(".") }.isEmpty)

        await cloud.setUploadsFail(false)
        try await eventually("断网时没送成的那份补送到了 Mac") {
            clock.advance(DiagnosticOutbox.lastRetry)
            try await inbox.check()
            let folders = try FileManager.default.contentsOfDirectory(at: inbox.directory, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix(".") }
            return try folders.flatMap { try FileManager.default.contentsOfDirectory(atPath: $0.path) }.contains { $0.hasPrefix("2026-01-05") }
        }
    }

    @Test func 没登录时发最近日志_到时限告诉你已存下_登上后送到Mac() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let accountChanges = NotificationCenter()
        let clock = ManualTiming()
        let sync = { AppServices.SyncSource.built { [accountChanges] in CloudSync(store: $0, accountChanges: accountChanges) { cloud } } }
        await cloud.setAccount(.noAccount)
        let phone = TestApp(sync: sync(), timing: clock.timing)
        let mac = TestApp(sync: sync())
        let services = phone.services!
        for side in [phone, mac] { side.services.startSync() }
        services.startDiagnostics()

        var told = false
        let sending = Task {
            defer { told = true }
            try await services.diagnostics.sendRecentLogs()
        }
        try await eventually("到时限有结果") {
            clock.advance(Diagnostics.sendLimit)
            return told
        }
        await #expect(throws: Diagnostics.Queued.self) { try await sending.value }

        await cloud.setAccount(.available)
        accountChanges.post(name: .CKAccountChanged, object: nil)
        let inbox = DiagnosticInbox(directory: mac.directory.appending(path: "DeviceLogs"), sync: try #require(mac.services.sync as? CloudSync))
        try await eventually("登上后那份日志送到了 Mac") {
            try await inbox.check()
            let folders = try FileManager.default.contentsOfDirectory(at: inbox.directory, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix(".") }
            return try folders.flatMap { try FileManager.default.contentsOfDirectory(atPath: $0.path) }.contains { $0.hasSuffix("-log.log") }
        }
    }
}
