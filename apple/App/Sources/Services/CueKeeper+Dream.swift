#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import Foundation

extension CueKeeper {
    func dreams() async {
        var tried: Int64 = 0
        do {
            for try await said in store.observe({ try $0.sessionMessagesThrough() }) {
                if progress.heard == nil {
                    progress.heard = said
                    save()
                }
                while let heard = progress.heard {
                    for await idle in Observations({ self.turn == nil }) where idle { break }
                    guard !Task.isCancelled else { return }
                    tried = await dream(after: heard, tried: max(tried, heard))
                    if progress.heard == heard { break }
                }
            }
        } catch {
            Self.log.error("Cue 订阅他在会话里说的话失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated static let heardBatch = 40
    nonisolated static let heardLimit = 200

    /// 听完才移书签（`heard`）。没听成的不逐句重试，再攒够一批连同它们一起听；只听最近 `heardLimit` 句，回回出错的那一批会被新说的挤出去。返回这次试到哪。
    private func dream(after heard: Int64, tried: Int64) async -> Int64 {
        var tried = tried
        var brain: (any HostedSession)?
        do {
            let fresh = try await store.said(after: tried, limit: Self.heardLimit)
            guard fresh.said.count >= Self.heardBatch, let profile = try await store.cueProfile(), case let settings = BrainSettings(profile, detour), let runtime = settings.runtime.known,
                  let launch = try await setup.launch(runtime)
            else { return tried }
            tried = fresh.through
            let said = try await store.said(after: heard, through: fresh.through, last: Self.heardLimit)
            let input = CuePrompt.dreamInput(said: said, pinned: CueMemoryView(try await store.cueMemory()).pinned)
            let started = try await startBrain(
                runtime, launch, model: settings.model, effort: .low, systemPrompt: CuePrompt.dream(runtime: runtime), tools: ["--dream"])
            brain = started
            try await started.send(input, images: [], id: UUID())
            if await finished(started) {
                progress.heard = fresh.through
                save()
            }
        } catch is CancellationError {
        } catch {
            Self.log.error("Cue 整理记忆没起来：\(error.localizedDescription, privacy: .public)")
        }
        await brain?.stop()()
        return tried
    }

    private func finished(_ brain: any HostedSession) async -> Bool {
        let events = brain.events, awake = setup.timing.awake, timing = store.timing, silence = setup.timing.silence, deadline = awake() + silence
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var failed = false
                for await event in events {
                    switch event {
                    case .failed(let reason):
                        failed = true
                        Self.log.error("Cue 整理记忆出错：\(reason, privacy: .public)")
                    case .turnFinished: return !failed
                    case .exited: return false
                    default: break
                    }
                }
                return false
            }
            group.addTask {
                while case let left = deadline - awake(), left > .zero {
                    do { try await timing.sleepUntil(timing.now() + left.seconds) } catch { return false }
                }
                Self.log.error("Cue 整理记忆 \(Int(silence.seconds / 60)) 分钟没做完，大脑像是卡住了：停掉，等下一次再看")
                return false
            }
            let done = await group.next() ?? false
            group.cancelAll()
            return done
        }
    }
}
#endif
