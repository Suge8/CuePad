#if DEBUG
nonisolated struct CueArgs: Decodable, DebugArgGroup {
    static let prefix = "Cue"
    /// `-CuePadCycle YES`：就绪后循环走过各个画面状态，录屏用
    let cycle: Bool
    /// `-CuePadCueCycleSeconds <秒>`：`-CuePadCueCycle` 各份样例之间的间隔
    let cycleSeconds: Double?
    /// `-CuePadCueDraft <文字>`（配 cue 画面）：Cue 的输入框里先有这句草稿
    let draft: String?
    /// `-CuePadCueFace hold|talk`（配 cue 画面）：Cue 页先看举着的那几件，还是对话；不给时照规矩定（`CueWatch.arriving`）
    let face: String?
    /// `-CuePadCueFocus YES`（配 cue 画面）：Cue 页的输入框一出现就聚焦
    let focus: Bool
    /// `-CuePadCueNotes YES`（配演示库、cue 画面）：动静走一遍，录屏用：来新的、收成一行、你回了一件（`cueNotesIfAsked`）
    let notes: Bool
    /// `-CuePadCueNow <hearing|failed|woke|delegating|asks|done|doneExpiring|afterDone|crowded|quiet|away|four|fourAsks|fourWorking|awayBusy|busy|reply>`：Cue 此刻钉成这份样例，页头、侧栏、小组件与实时活动都按它画
    let now: String?
    /// `-CuePadCueOverdue YES`（配演示库）：演示的定时里周会那条摆成到点还没做完（过点未做）
    let overdue: Bool
    /// `-CuePadCuePresence <名>`：Cue 页摆成哪种在场状态，取值见 `seedPresence` 与 `seedCue`；unchosen 是还没选过在哪台 Mac 上运行（演示的几台 Mac 都在，手机 Cue 面板就地选）；clear 是没有等你的事
    let presence: String?
    /// `-CuePadCueSky dawn|day|dusk|night`（配 cue 画面）：Cue 页的天空钉成这个时段，不按钟点与外观换
    let sky: String?
    /// `-CuePadCueStale YES`：Cue 页摆成对话停滞的样子
    let stale: Bool
    /// `-CuePadCueWakes <秒>`（配 `-CuePadCuePresence asleep -CuePadDemoMac YES`）：那台演示 Mac 睡这么久之后醒来：先写好回答、等它醒来再发的那一段
    let wakes: Double?
}
#endif
