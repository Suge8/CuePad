#if os(iOS)
import AVFoundation
import CueStore
import os

/// 一通电话对 iOS 音频会话的唯一一次占用（`VoiceAudio` 持有）：建出来时先同步装好监听再激活，激活不成就当场停用、还原、抛出；
/// `end()` 摘监听、停用并还原原来的类别，只做一次。系统收走会话（来电、Siri、闹钟）或媒体服务重置时调 `interrupted`；
/// 只认来源标明是系统的停用：App 自己停用的（这通或上一通的 `end()`，通知可能晚到）、来源不明的都不算。
final class VoiceAudioSession {
    private let previous: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)
    private var observers: [any NSObjectProtocol] = []
    private var interrupted: () -> Void
    private var ended = false
    private static let log = Logger(subsystem: AppIdentity.id, category: "voice")

    init(interrupted: @escaping () -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        previous = (session.category, session.mode, session.categoryOptions)
        self.interrupted = interrupted
        let center = NotificationCenter.default
        observers = [
            Self.observeSystemTakeover(center, session) { [weak self] in MainActor.assumeIsolated { self?.interrupt() } },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupt() }
            },
        ]
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
        } catch {
            end()
            throw error
        }
    }

    func end() {
        guard !ended else { return }
        ended = true
        interrupted = {}
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        // 两步各做各的：停用失败（还有别的 I/O 在跑）也要把类别还回去
        let session = AVAudioSession.sharedInstance()
        do { try session.setActive(false, options: .notifyOthersOnDeactivation) }
        catch { Self.log.error("Voice audio session not deactivated: \(error.localizedDescription, privacy: .public)") }
        do { try session.setCategory(previous.category, mode: previous.mode, options: previous.options) }
        catch { Self.log.error("Voice audio category not restored: \(error.localizedDescription, privacy: .public)") }
    }

    /// iOS 26 没有停用通知与来源，用中断开始：它只在别人收走会话时发，App 自己停用不发。
    private static func observeSystemTakeover(_ center: NotificationCenter, _ session: AVAudioSession,
                                              _ takenOver: @escaping @Sendable () -> Void) -> any NSObjectProtocol {
        if #available(iOS 27, *) {
            return center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: session, queue: .main) { note in
                let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
                if context?.source == .system { takenOver() }
            }
        }
        return center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            if type == .began { takenOver() }
        }
    }

    private func interrupt() {
        let notify = interrupted
        interrupted = {}
        notify()
    }
}
#endif
