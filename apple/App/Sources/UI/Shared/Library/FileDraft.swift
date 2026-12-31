import CueStore
import CueText
import Foundation

/// 一份文件正在改的样子。Mac 上那份是唯一的事实；这里只记三样：从哪一版改起的（`base`）、手上的字、发过哪几版还没写成（`sent`）。
/// 「在路上」「有没发的」都由这三样推出来（`state`），手机上三样一起留底：App 关了再开也接得上。
@Observable
final class FileDraft {
    let file: LibraryFile
    private let host: String
    @ObservationIgnored let handle = CardEditing.Handle()
    @ObservationIgnored private(set) var body: String
    private(set) var name = ""
    private(set) var summary = ""
    @ObservationIgnored private var document: SkillDocument?
    private(set) var base: String
    /// 和 Mac 上那份不一样
    private(set) var dirty = false
    /// 手上的字不是最后发出去的那一版
    private(set) var unsent = false
    private(set) var blank: Bool
    /// 发出去还没写成的几版（指纹），先后排着。Mac 上出现其中一版，就是它写成了
    private var sent: [String]
    /// 那边刚改过、没写进去的那一版（指纹）：新的一到，合好了接着发
    @ObservationIgnored private var refused: String?
    /// 和我的改在同一处的那一版
    private var clash: String?
    /// 撞着的那几处，两边各是什么
    private(set) var clashes: [TextMerge.Clash] = []
    private var news: News? { didSet { settle() } }
    @ObservationIgnored private var settling: Task<Void, Never>?
    var previewing = DebugHooks.mergePreview
    var retire: Set<InstructionSource.Origin> = []
    @ObservationIgnored private weak var workspace: Workspace?
    @ObservationIgnored private var autosave: Autosave?
    /// 那边来的新版还没跟上的：输入法没上屏、或手上这一件还没办完
    @ObservationIgnored private var held: String??

    enum State: Equatable {
        case idle
        case saving
        case saved
        case followed
        case conflict(file: String)
        case failed
    }

    private enum News { case saved, followed, failed }

    var state: State {
        if let clash { return .conflict(file: clash) }
        if unsent { return news == .failed ? .failed : .idle }
        if !sent.isEmpty { return .saving }
        return switch news {
        case .saved: .saved
        case .followed: .followed
        case .failed, nil: .idle
        }
    }

    var conflicted: Bool { clash != nil }

    var text: String { document.map { $0.with(name: name, description: summary, body: body) } ?? body }

    init(_ file: LibraryFile, text: String?, on host: String, workspace: Workspace) {
        self.file = file
        self.host = host
        let kept = workspace.services.settings.unsentFile(FileDraftKey(host: host, file: file)), now = kept?.text ?? text ?? ""
        _base = kept?.base ?? text ?? ""
        _sent = kept?.sent ?? []
        body = ""
        self.workspace = workspace
        blank = Self.isBlank(now)
        load(now)
        mark()
        if kept != nil { follow(text) }
        #if os(macOS)
        autosave = Autosave(save: { [weak self] in try await self?.write() }, onError: { _ in })
        #else
        // 点过发送、App 又关过的：接着等那一次
        if state == .saving { Task { await send() } }
        #endif
    }

    func changed(body next: String) {
        body = next
        edited()
    }

    func changed(name next: String) {
        name = next
        edited()
    }

    func changed(summary next: String) {
        summary = next
        edited()
    }

    func fill(_ text: String) {
        handle.replace(text)
        changed(body: text)
    }

    private func edited() {
        mark()
        // 撞着时接着改：照新的字再对一遍，对得上了自己就合好
        if held == nil { held = clash.map(Optional.some) }
        catchUp()
        if !conflicted { autosave?.changed() }
    }

    func send() async { try? await write() }

    private func write() async throws {
        let text = text, version = LibraryEdit.base(of: text)
        guard let workspace, dirty || !sent.isEmpty else { return }
        if sent.last != version { sent.append(version) }
        news = nil
        mark()
        do {
            try await workspace.saveFile(LibraryEdit(file: file, base: LibraryEdit.base(of: base), earlier: sent.dropLast(), text: text), on: host)
            landed(version, text)
        } catch {
            // 已经不作数的那次（合过、撤回了）不报
            guard let index = sent.firstIndex(of: version) else { return }
            sent.remove(at: index)
            if case AgentLibraryError.changedOnMac = error {
                refused = version
            } else {
                news = .failed
                workspace.fail(error)
            }
            mark()
            throw error
        }
    }

    /// 发出去的这一版写成了，排在它前面的也都过去了
    private func landed(_ version: String, _ text: String) {
        guard let index = sent.firstIndex(of: version) else { return }
        sent.removeFirst(index + 1)
        base = text
        mark()
        if sent.isEmpty, !dirty { news = .saved }
    }

    /// Mac 上此刻的那份
    func follow(_ file: String?) {
        held = .some(file)
        catchUp()
    }

    private func catchUp() {
        guard let held, !handle.composing else { return }
        // 正有值在变，多半就是这份草稿自己的：这时插进去，那一件手里的就都过时了
        if SettledRegistrar.isChanging {
            Task { catchUp() }
            return
        }
        self.held = nil
        meet(held)
    }

    private func meet(_ file: String?) {
        let file = file ?? "", version = LibraryEdit.base(of: file), clashed = conflicted
        if sent.contains(version) { return landed(version, file) }
        clash = nil
        if file == text {
            (base, sent) = (file, [])
            mark()
            if clashed {
                autosave?.discard()
                news = .saved
            }
            return
        }
        guard file != base else {
            if clashed, dirty { autosave?.changed() }
            return
        }
        guard dirty || !sent.isEmpty else { return replace(with: file) }
        let sending = !unsent || refused == LibraryEdit.base(of: text), merge = TextMerge(base: base, mine: text, theirs: file)
        sent = []
        autosave?.discard()
        clashes = merge.clashes
        guard !merge.parted else {
            clash = file
            return mark()
        }
        rebase(on: file, as: merge.text)
        // 点过发送、那边先改了的：合好了接着发，不用他再点一次
        if sending { Task { await send() } } else { autosave?.changed() }
    }

    /// 只有撞上的那几行听那边的，他别处的改动照样留着。
    func takeFile() {
        guard let file = clash else { return }
        let merged = TextMerge(base: base, mine: file, theirs: text).text
        if merged == file { return replace(with: file) }
        rebase(on: file, as: merged)
        autosave?.changed()
    }

    func keepMine() async {
        guard let file = clash else { return }
        rebase(on: file, as: TextMerge(base: base, mine: text, theirs: file).text)
        try? await write()
    }

    /// 没写进去的都不要了，发出去还没写的也撤回。
    func discard() {
        if !sent.isEmpty { workspace?.withdraw(file, on: host) }
        replace(with: clash ?? base)
    }

    private func rebase(on file: String, as merged: String) {
        (base, clash) = (file, nil)
        load(merged)
        handle.replace(body)
        mark()
    }

    private func replace(with file: String) {
        autosave?.discard()
        (base, sent, clash) = (file, [], nil)
        load(file)
        handle.replace(body)
        mark()
        news = .followed
    }

    private func load(_ text: String) {
        guard case .skill = file else {
            body = text
            return
        }
        let document = SkillDocument(text)
        self.document = document
        name = document.name ?? ""
        summary = document.description ?? ""
        body = document.body
    }

    private func mark() {
        let text = text
        if dirty != (text != base) { dirty = text != base }
        let unsent = sent.last.map { $0 != LibraryEdit.base(of: text) } ?? dirty
        if self.unsent != unsent { self.unsent = unsent }
        #if os(iOS)
        workspace?.services.settings.keepUnsent(dirty || !sent.isEmpty ? UnsentFile(base: base, text: text, sent: sent) : nil, for: FileDraftKey(host: host, file: file))
        #endif
        if blank != Self.isBlank(text) { blank.toggle() }
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    #if os(iOS)
    /// 发出去了，等那台 Mac 开机
    var awaitsMac: Bool { state == .saving && workspace?.isOff(host) == true }
    #endif

    var shownState: String? {
        #if os(iOS)
        if awaitsMac { return String(localized: "Mac 上线后自动保存") }
        if state == .saving, workspace?.services.syncing.fileWait == .offline { return String(localized: "无法连接 iCloud，恢复后自动发送") }
        #endif
        return Self.shown(state, unsent: unsent)
    }

    static var longestShownState: String {
        [State.saving, .saved, .followed, .failed, .idle].compactMap { shown($0, unsent: true) }.max { $0.count < $1.count } ?? ""
    }

    private static func shown(_ state: State, unsent: Bool) -> String? {
        #if os(macOS)
        switch state {
        case .saving: SaveState.saving.text
        case .saved: SaveState.saved.text
        case .followed: String(localized: "已更新为最新内容")
        case .failed: SaveState.failed.text
        case .idle, .conflict: nil
        }
        #else
        switch state {
        case .saving: String(localized: "正在发往 Mac…")
        case .saved: String(localized: "已保存到 Mac")
        case .followed: String(localized: "已更新为 Mac 版本")
        case .failed: String(localized: "发送失败")
        case .idle: unsent ? String(localized: "有未发送改动") : nil
        case .conflict: nil
        }
        #endif
    }

    /// 「已保存」「已更新」说一会儿就收起，那一页还开不开着都一样。
    private func settle() {
        settling?.cancel()
        guard news == .saved || news == .followed else { return }
        #if os(iOS)
        let awaitsMac = true
        #else
        let awaitsMac = false
        #endif
        settling = Task { [weak self] in if await SaveState.linger(awaitsMac: awaitsMac) { self?.news = nil } }
    }

    func leave() async {
        try? await autosave?.flush()
    }
}
