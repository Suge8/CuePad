import CueStore
import CueTestSupport
import SwiftUI
import Testing
@testable import CuePad

/// 一条自造的对话摆在真窗口里，照他的样子动手：手机上是真手指，Mac 上是触控板。看的只有屏上画着的：他正读着的那句在哪，连同还没走完的滑动。
final class ChatStage {
    let window: ShownWindow
    private let app = TestApp()
    private let recorder: StateRecorder

    /// 点通知进来。`said`：之前就说过的。`round`：进来时它正做着的那一轮。`waiting`：他接着说了、它还没读到的一句。
    /// 服务不起（`AppServices.start`）：Mac 上它会看键盘鼠标多久没动，半夜跑就当他不在看
    init(_ said: [ChatMessage], running round: Round? = nil, waiting: String? = nil) async throws {
        recorder = try await app.runtimeRecorder(on: "mac-a")
        window = try ShownWindow.chat(app.services)
        try await write(said, running: round)
        if let waiting {
            _ = try await app.services.store.requestDelivery(waiting, to: SendTarget(kind: .piSession, name: Talk.session, ref: Talk.session), on: "mac-a")
        }
        app.services.pendingDeepLink = .session(SessionState.recordID(sessionID: Talk.session))
        try await eventually("对话打开") { window.step(.previous) != nil && window.motion != nil }
        try await rest()
    }

    isolated deinit { window.close() }

    // MARK: 来了新的

    /// 来了新的，等它摆上屏、画面歇下。会话那一行（它正做着的那一轮 `round`；歇下了的带着回答的开头 `replied`）与各条消息到手机上分两条队列：要分先后就分两次
    func arrive(_ messages: [ChatMessage] = [], running round: Round?, replied: String? = nil) async throws {
        let before = window.motion?.height
        try await write(messages, running: round, replied: replied)
        for _ in 0..<60 where window.motion?.height == before { await NextFrame.wait() }
        try await rest()
    }

    func write(_ messages: [ChatMessage] = [], running round: Round?, replied: String? = nil) async throws {
        var tools = round?.tools
        tools?.since = round?.you.at
        try await recorder.update(sessionID: Talk.session, state: round == nil ? .settled : .tool, title: Talk.session, turnStartedAt: round?.you.at)
        try await app.services.store.writeTranscript(SessionTranscript(
            sessionID: Talk.session, messages: messages, recap: Recap(lastReply: replied, pendingPrompt: round?.you.text, pendingTools: tools)))
    }

    /// 画面歇下了：滚到哪、落后多少、内容多高都不再变
    func rest() async throws {
        var last = window.motion, still = 0
        let end = ContinuousClock.now + conditionBudget
        while still < 15 {
            guard ContinuousClock.now < end else { throw TimedOut(description: "画面一直没歇下") }
            await NextFrame.wait()
            let now = window.motion
            still = now == last ? still + 1 : 0
            last = now
        }
    }

    // MARK: 动手

    /// 点右下角的一步
    func tap(_ step: ChatStep) async throws {
        try await eventually("有这一步可点") { window.step(step) != nil }
        await window.tap(try #require(window.step(step)))
    }

    /// 点叫这个名字的钮、旁白提示是这句的，或以它开头的一段字
    func tap(_ name: String) async throws {
        func found() -> ShownWindow.Element? {
            let shown = window.elements.filter { window.bounds.contains($0.frame) }
            return shown.first { $0.isButton && ($0.words == name || $0.hint == name) } ?? shown.first { !$0.isButton && $0.words.hasPrefix(name) }
        }
        try await eventually("有「\(name)」可点") { found() != nil }
        await window.tap(try #require(found()))
    }

    /// 在回复框里写好一句，发出去
    func say(_ text: String) async throws {
        app.services.settings.replyDraftBinding(for: SessionState.recordID(sessionID: Talk.session)).wrappedValue.text = text
        try await rest()
        try await tap("发送")
        try await rest()
    }

    /// 甩一下，松手以后靠惯性接着走。往下是往回翻
    func fling(_ distance: CGFloat) async { await window.swipe(distance, over: .milliseconds(120)) }

    /// 拖过去，停住（做完 `held`）再松手，没有惯性
    func drag(_ distance: CGFloat, held: @escaping () async throws -> Void = {}) async throws {
        try await window.swipe(distance, over: .milliseconds(200), held: held)
    }

    /// 往回翻到读着 `words`：写着它的那一块停在眼前靠上
    func turn(to words: String) async throws {
        for _ in 1...12 {
            let way = window.drawn(words).map { 250 - $0.minY } ?? 400
            if abs(way) < 20 { return try #require(window.step(.latest) != nil, "还贴着最新，没翻开") }
            try await drag(min(way, 400))
            try await rest()
        }
        throw TimedOut(description: "翻不到「\(words)」")
    }

    // MARK: 看屏上

    /// 他正读着哪句：几句里头一句露在眼前中间的（说完的一条回答整条是一块）
    func reading(_ words: [String]) throws -> String {
        let elements = window.elements.filter { $0.frame.minY < 500 && $0.frame.maxY > 120 }
        return try #require(words.first { word in elements.contains { $0.words.contains(word) } }, "眼前一句都没有")
    }

    /// 眼前最靠上的是他自己说的第几问，在哪
    func asked() throws -> (round: Int, top: CGFloat) {
        let elements = window.elements, top = try #require(window.openTop) - 1
        return try #require((1...40).compactMap { round in elements.first { $0.words.contains("第\(round)问") }.map { (round, $0.frame.minY) } }
            .filter { $0.1 > top }.min { $0.1 < $1.1 }, "眼前没有自己说的话")
    }

    /// 露在眼前：写着它的那一块收尾在页头底下、回复框上面（长的一段开头常在屏外）
    func shows(_ words: String) -> Bool {
        guard let box = window.replyTop, let place = window.drawn(words) else { return false }
        return (0...box).contains(place.maxY)
    }

    /// 从 `act` 起到画面歇下，写着 `words` 的那一块每次上屏时的上沿在哪；不在了的是 `nil`
    func track(_ words: String, _ act: () async throws -> Void) async throws -> Track { try await track({ $0.drawn(words) }, act) }

    /// 末尾干着活的那只
    func trackFigure(_ act: () async throws -> Void) async throws -> Track { try await track(\.figure, act) }

    private func track(_ place: @escaping (ShownWindow) -> CGRect?, _ act: () async throws -> Void) async throws -> Track {
        let track = Track(first: try #require(place(window)?.minY, "不在屏上"))
        let watch = window.afterEachCommit { [window] in track.tops.append(place(window)?.minY) }
        defer { watch.stop() }
        try await act()
        try await rest()
        track.tops.append(place(window)?.minY)
        return track
    }

    final class Track {
        fileprivate(set) var tops: [CGFloat?]

        init(first: CGFloat) { tops = [first] }

        private var seen: [CGFloat] { tops.map { $0 ?? .infinity } }

        /// 离开始的地方最远到过多远，哪边都算；中途不在了的没有边
        var strayed: CGFloat { seen.map { abs($0 - seen[0]) }.max()! }

        /// 该一路往下走（露出更早的）的，途中倒着走过多远
        var turnedBack: CGFloat { seen.reduce(into: (low: seen[0], back: CGFloat(0))) { ($0.low, $0.back) = (max($0.low, $1), max($0.back, max($0.low, $1) - $1)) }.back }

        /// 从最靠上的那一刻起，往下走了多远
        var climbed: CGFloat { seen.last! - seen.min()! }

        /// 一帧里最多挪了多远
        var leapt: CGFloat { zip(seen, seen.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }

        /// 最后离开始的地方多远，往下为正
        var moved: CGFloat { seen.last! - seen[0] }
    }
}

/// 两端一样的
extension ShownWindow {
    /// 屏上的一个元素。`node` 是系统给的那个，`frame` 是它排在窗口的哪（左上为原点）
    struct Element {
        let node: AnyObject
        let words: String, hint: String?
        let isButton: Bool
        let frame: CGRect
    }

    /// 对话的滚动区：滚到哪、内容多高、画面还落后多少（往下为正）
    struct Motion: Equatable {
        let top, height, lag: CGFloat
    }

    /// 右下角的一步；没摆着的没有
    func step(_ step: ChatStep) -> Element? {
        let title = String(localized: step.title)
        return elements.first { $0.isButton && $0.words.hasPrefix(title) }
    }
}
