import CueStore
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

nonisolated struct LaunchPreference: Codable, Equatable, Sendable {
    var agent: AgentKind
    var models: [AgentKind: ModelKey] = [:]
    var thinking: ThinkingLevel?
    var fast = false
}

#if os(macOS)
/// 在跑的会话「做到哪了」由谁写、多久写一次（`ProgressWriter`）。会话在这台 Mac 上跑、模型是这台 Mac 上的，所以存本机。
nonisolated struct ProgressPreference: Codable, Equatable, Sendable {
    static let intervals = [2, 5, 10, 30]
    static let efforts: [ThinkingLevel] = [.low, .medium, .high]

    struct Pace: Equatable {
        let asksModel: Bool
        let interval: Duration
    }

    /// 关着时不请模型写，用 AI 最近说的那句：不花钱，固定一分钟一换
    var asksModel = true
    var minutes = 5
    /// 由谁写（`LineWriter`）：空着是会话自己那家；`model` 是那一家的，空着是便宜的
    var writer: AgentKind? { didSet { if writer != oldValue { model = nil } } }
    var model: ModelKey?
    var thinking = ThinkingLevel.low

    var pace: Pace { Pace(asksModel: asksModel, interval: .seconds(asksModel ? minutes * 60 : 60)) }
}
#endif

@Observable
final class AppSettings {
    enum Theme: String, CaseIterable, Sendable {
        case system, light, dark
    }

    private static let draftDelay: Duration = .milliseconds(400)

    enum Key {
        static let theme = "theme"
        #if os(macOS)
        static let alerts = "alerts"
        static let connectedAgents = "connectedAgents"
        static let remoteControl = "remoteControl"
        static let progress = "progress"
        #endif
        static let replyDrafts = "replyDrafts"
        static let unsentFiles = "unsentFiles"
        static let launchDefault = "launchDefault"
        static let projectLaunches = "projectLaunches"
        static let navigationPane = "navigationPane"
        static let layout = "layout"
        static let railExpanded = "railExpanded"
        static let railOpenProjects = "railOpenProjects"
        static let cueOpen = "cueOpen"
        static let cueLeft = "cueLeft"
        static let remoteDevices = "remoteDevices"
        static let remoteLastHost = "remoteLastHost"
        static let remoteBinding = "remoteBinding"
        static let remoteViewing = "remoteViewing"
        static let sounds = AlertTone.enabledKey
    }

    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private var replyDrafts: [UUID: ReplyDraftSlot] = [:]
    /// 改了还没写进 Mac 的：多一份少一份才是它变，打字只变里面那一份
    private var unsentFiles: [FileDraftKey: UnsentSlot] = [:]
    @ObservationIgnored private var draftTimer: Task<Void, Never>?

    var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: Key.theme) } }
    #if os(macOS)
    var alerts: AlertPreferences { didSet { defaults.set(alerts.stored, forKey: Key.alerts) } }
    var connectedAgents: Set<AgentKind> { didSet { defaults.set(connectedAgents.map(\.rawValue).sorted(), forKey: Key.connectedAgents) } }
    /// 允许手机遥控这台 Mac（默认开）：只由 `AppServices.setRemoteControl` 写，存本机、不同步，别的设备改不了它。
    var remoteControl: Bool { didSet { defaults.set(remoteControl, forKey: Key.remoteControl) } }
    var progress: ProgressPreference { didSet { defaults.set(try? JSONEncoder().encode(progress), forKey: Key.progress) } }
    /// 按名字存的几项（快捷键、窗口位置，`AppSettings+Mac`）：有哪些名字由用它的一方定，所以头一次读到时才从盘上取，改过的都在这里。
    @ObservationIgnored var named: [String: String] = [:] {
        didSet { for (key, value) in named where oldValue[key] != value { defaults.set(value, forKey: key) } }
    }
    #endif
    var sounds: Bool { didSet { defaults.set(sounds, forKey: Key.sounds) } }

    private(set) var launchDefault: LaunchPreference { didSet { defaults.set(try? JSONEncoder().encode(launchDefault), forKey: Key.launchDefault) } }
    private(set) var projectLaunches: [UUID: LaunchPreference] {
        didSet { defaults.set(try? JSONEncoder().encode(projectLaunches), forKey: Key.projectLaunches) }
    }

    func launchPreference(for project: UUID?) -> LaunchPreference { project.flatMap { projectLaunches[$0] } ?? launchDefault }

    func setLaunchPreference(for project: UUID?, _ change: (inout LaunchPreference) -> Void) {
        var preference = launchPreference(for: project)
        change(&preference)
        launchDefault = preference
        if let project { projectLaunches[project] = preference }
    }

    func launchChoice(on mac: MacAgents, in project: UUID?) throws -> AgentModelChoice {
        let last = launchPreference(for: project)
        let agent = try mac.launchAgent(last.agent)
        let model = last.models[agent.kind].flatMap { key in agent.models.contains { $0.key == key } ? key : nil }
        return AgentModelChoice(host: mac.hostID, agents: mac.agents, agent: agent.kind, model: model, thinking: last.thinking, fast: last.fast)
    }

    var navigationPane: NavigationPane { didSet { defaults.set(navigationPane.rawValue, forKey: Key.navigationPane) } }
    /// 上次的导航与宽屏各块的宽度比，只由 `Workspace` 在 `savePoints` 时写：退出、更新重开，手机被系统收掉后重开，都摆回这样。存本机、不同步；没存过（旧版本）就照新开的样子。
    @ObservationIgnored var layout: Workspace.SavedLayout? { didSet { defaults.set(try? JSONEncoder().encode(layout), forKey: Key.layout) } }
    var railExpanded: Bool { didSet { defaults.set(railExpanded, forKey: Key.railExpanded) } }
    var railOpenProjects: Set<UUID> { didSet { defaults.set(railOpenProjects.map(\.uuidString), forKey: Key.railOpenProjects) } }
    var cueOpen: Bool { didSet { defaults.set(cueOpen, forKey: Key.cueOpen) } }
    @ObservationIgnored var cueLeft: Date? { didSet { defaults.set(cueLeft, forKey: Key.cueLeft) } }

    var remoteDevices: [String: String] { didSet { defaults.set(remoteDevices, forKey: Key.remoteDevices) } }
    var remoteLastHost: String? { didSet { defaults.set(remoteLastHost, forKey: Key.remoteLastHost) } }
    var remoteBinding: RemoteBinding? { didSet { defaults.set(remoteBinding?.stored, forKey: Key.remoteBinding) } }
    var remoteViewing: [String: String] { didSet { defaults.set(remoteViewing, forKey: Key.remoteViewing) } }

    func replyDraft(for session: UUID) -> ComposerDraft {
        let slot = slot(session)
        var draft = slot.draft
        draft.notes = slot.notes
        draft.answer = slot.answer
        return draft
    }

    /// 只读答的是哪一问、选好了哪几项：读整份草稿的话，每打一个字都跟着重算。
    func draftAnswer(for session: UUID) -> DraftAnswer { slot(session).answer }

    func pick(_ picked: DraftAnswer.Picked, for session: UUID) {
        let slot = slot(session)
        guard slot.answer.picked != picked else { return }
        slot.answer.picked = picked
        saveDraftsSoon()
    }

    func replyNotes(for session: UUID) -> [ReplyNote] { slot(session).notes }

    private func slot(_ session: UUID) -> ReplyDraftSlot {
        if let slot = replyDrafts[session] { return slot }
        let slot = ReplyDraftSlot()
        replyDrafts[session] = slot
        return slot
    }

    func setReplyDraft(_ draft: ComposerDraft, for session: UUID) {
        var rest = draft, answer = draft.answer
        rest.notes = []
        rest.answer = DraftAnswer()
        if draft.wordless { answer.prompt = nil }
        let slot = slot(session)
        slot.draft = rest
        if slot.answer != answer { slot.answer = answer }
        setReplyNotes(draft.notes, for: session)
    }

    func setReplyNotes(_ notes: [ReplyNote], for session: UUID) {
        let slot = slot(session)
        if slot.notes != notes { slot.notes = notes }
        saveDraftsSoon()
    }

    var unsentKeys: some Sequence<FileDraftKey> { unsentFiles.keys }

    func unsentFile(_ key: FileDraftKey) -> UnsentFile? { unsentFiles[key]?.file }

    func keepUnsent(_ file: UnsentFile?, for key: FileDraftKey) {
        guard unsentFile(key) != file else { return }
        if let slot = unsentFiles[key], let file { slot.file = file } else { unsentFiles[key] = file.map(UnsentSlot.init) }
        saveDraftsSoon()
    }

    private func saveDraftsSoon() {
        draftTimer?.cancel()
        draftTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.draftDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func editReplyNote(at place: ReplyNote, in session: UUID) -> ReplyNote.Edit {
        replyNotes(for: session).first { $0.marksSamePlace(as: place) }.map { ReplyNote.Edit(note: $0, fresh: false) }
            ?? ReplyNote.Edit(note: place, fresh: true)
    }

    func editReplyNote(_ id: UUID, in session: UUID) -> ReplyNote.Edit? {
        replyNotes(for: session).first { $0.id == id }.map { ReplyNote.Edit(note: $0, fresh: false) }
    }

    /// 批注写完了：字删光的就是不要这条。
    func finish(_ edit: ReplyNote.Edit, text: String, order: [UUID], in session: UUID) {
        if !text.isEmpty { save(edit, text: text, order: order, in: session) } else if !edit.fresh { removeReplyNote(edit.note.id, in: session) }
    }

    private func save(_ edit: ReplyNote.Edit, text: String, order: [UUID], in session: UUID) {
        var notes = replyNotes(for: session), note = edit.note
        note.note = text
        if edit.fresh {
            notes = ReplyNote.sorted(notes + [note], by: order)
        } else if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index] = note
        }
        setReplyNotes(notes, for: session)
    }

    func quote(_ preview: PreviewItem, in entry: UUID, for session: UUID) {
        let notes = replyNotes(for: session)
        guard !notes.contains(where: { $0.preview == preview.id }) else { return }
        setReplyNotes(notes + [ReplyNote(quoting: preview, in: entry)], for: session)
    }

    func quote(_ element: ReplyNote.Element, for session: UUID) {
        let notes = replyNotes(for: session)
        guard !notes.contains(where: { $0.element?.page == element.page && $0.element?.selector == element.selector }) else { return }
        setReplyNotes(notes + [ReplyNote(picking: element)], for: session)
    }

    func annotate(_ preview: PreviewItem, _ text: String, in entry: UUID, for session: UUID) {
        var notes = replyNotes(for: session)
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines), index = notes.firstIndex { $0.preview == preview.id }
        if let index {
            if said.isEmpty, !notes[index].note.isEmpty { notes.remove(at: index) } else { notes[index].note = said }
        } else if !said.isEmpty {
            var note = ReplyNote(quoting: preview, in: entry)
            note.note = said
            notes.append(note)
        }
        setReplyNotes(notes, for: session)
    }

    func removeReplyNote(_ id: UUID, in session: UUID) {
        setReplyNotes(replyNotes(for: session).filter { $0.id != id }, for: session)
    }

    func flush() {
        guard let timer = draftTimer else { return }
        timer.cancel()
        draftTimer = nil
        defaults.set(try? JSONEncoder().encode(replyDrafts.compactMapValues(\.saved)), forKey: Key.replyDrafts)
        defaults.set(try? JSONEncoder().encode(unsentFiles.mapValues(\.file)), forKey: Key.unsentFiles)
    }

    var draftTexts: [String] { replyDrafts.values.map(\.draft.text) }

    /// 删除全部数据时：会话回复框里没发出去的草稿也是你写的内容。
    func forgetDrafts() {
        draftTimer?.cancel()
        draftTimer = nil
        (replyDrafts, unsentFiles) = ([:], [:])
        defaults.removeObject(forKey: Key.replyDrafts)
        defaults.removeObject(forKey: Key.unsentFiles)
    }

    func draftPreview(for session: UUID) -> String? { replyDraft(for: session).preview }

    private static func decoded<T: Decodable>(_ type: T.Type, _ key: String, in defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            AppServices.log.error("设置 \(key, privacy: .public) 解不出来，原样留在 \(key, privacy: .public).undecodable：\(String(describing: error), privacy: .public)")
            defaults.set(data, forKey: key + ".undecodable")
            defaults.removeObject(forKey: key)
            return nil
        }
    }

    init(defaults: UserDefaults, soundsByDefault: Bool) {
        DebugHooks.dropLaunchArguments(from: defaults)
        self.defaults = defaults
        theme = defaults.string(forKey: Key.theme).flatMap(Theme.init(rawValue:)) ?? .system
        #if os(macOS)
        alerts = AlertPreferences(stored: defaults.dictionary(forKey: Key.alerts))
        connectedAgents = Set((defaults.stringArray(forKey: Key.connectedAgents) ?? []).compactMap(AgentKind.init(rawValue:)))
        remoteControl = defaults.object(forKey: Key.remoteControl) as? Bool ?? true
        progress = Self.decoded(ProgressPreference.self, Key.progress, in: defaults) ?? ProgressPreference()
        #endif
        sounds = AlertTone.enabled(in: defaults, byDefault: soundsByDefault)
        launchDefault = Self.decoded(LaunchPreference.self, Key.launchDefault, in: defaults) ?? LaunchPreference(agent: .pi)
        projectLaunches = Self.decoded([UUID: LaunchPreference].self, Key.projectLaunches, in: defaults) ?? [:]
        navigationPane = defaults.string(forKey: Key.navigationPane).flatMap(NavigationPane.init(rawValue:)) ?? .projects
        layout = Self.decoded(Workspace.SavedLayout.self, Key.layout, in: defaults)
        railExpanded = defaults.object(forKey: Key.railExpanded) as? Bool ?? true
        railOpenProjects = Set((defaults.stringArray(forKey: Key.railOpenProjects) ?? []).compactMap(UUID.init(uuidString:)))
        cueOpen = defaults.object(forKey: Key.cueOpen) as? Bool ?? true
        cueLeft = defaults.object(forKey: Key.cueLeft) as? Date
        remoteDevices = defaults.dictionary(forKey: Key.remoteDevices) as? [String: String] ?? [:]
        remoteLastHost = defaults.string(forKey: Key.remoteLastHost)
        remoteBinding = RemoteBinding(stored: defaults.dictionary(forKey: Key.remoteBinding))
        remoteViewing = defaults.dictionary(forKey: Key.remoteViewing) as? [String: String] ?? [:]
        replyDrafts = (Self.decoded([UUID: SavedDraft].self, Key.replyDrafts, in: defaults) ?? [:]).mapValues(ReplyDraftSlot.init)
        unsentFiles = (Self.decoded([FileDraftKey: UnsentFile].self, Key.unsentFiles, in: defaults) ?? [:]).mapValues(UnsentSlot.init)
        for name in Self.savePoints {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
    }

    /// 只在内存里跟着变的设置在这些时刻落盘：离开前台（手机进后台、被系统收掉之前都先经过它）与退出（含更新重开）。被强杀时丢掉最后一次离开之后的变化。
    #if canImport(UIKit)
    static let savePoints = [UIApplication.willResignActiveNotification, UIApplication.willTerminateNotification]
    #else
    static let savePoints = [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification]
    #endif
}

/// 手机上改了、还没写进 Mac 的一份文件：从哪一版改起的，和发过的几版（`FileDraft`）
struct UnsentFile: Codable, Equatable {
    let base: String
    let text: String
    let sent: [String]
}

@Observable
private final class UnsentSlot {
    var file: UnsentFile

    init(_ file: UnsentFile) { self.file = file }
}

@Observable
private final class ReplyDraftSlot {
    var draft = ComposerDraft()
    var notes: [ReplyNote] = []
    var answer = DraftAnswer()

    init() {}

    init(_ saved: SavedDraft) {
        draft.text = saved.text
        notes = saved.notes
        answer = saved.answer ?? DraftAnswer()
    }

    var saved: SavedDraft? {
        draft.wordless && notes.isEmpty && answer.picked?.picks.isEmpty != false
            ? nil : SavedDraft(text: draft.text, notes: notes, answer: answer)
    }
}

private struct SavedDraft: Codable {
    var text: String
    var notes: [ReplyNote]
    var answer: DraftAnswer?
}
