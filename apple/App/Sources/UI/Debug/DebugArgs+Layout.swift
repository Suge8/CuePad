#if DEBUG
nonisolated struct LayoutArgs: Decodable, DebugArgGroup {
    static let prefix = ""
    /// `-CuePadBeside <会话>`（宽屏）：主区右半并排开这个演示会话（左半是 `-CuePadSession`）
    let beside: String?
    /// `-CuePadBesideCard YES`（宽屏）：这一排最右再并排一条灵感（`-CuePadCard` 挑哪条）：开着项目页就取这个项目的，否则取默认项目的
    let besideCard: Bool
    /// `-CuePadCompact <宽>`（iPad）：按这么宽的窄窗口画（分屏、台前调度；紧凑尺寸类）；不给时 iPad 的调试实例起来先铺满屏
    let compact: Double?
    /// `-CuePadCuePanel YES`（配 cue 画面）：页头一出现就展开成面板
    let cuePanel: Bool
    /// `-CuePadGeometryLoop YES`（仅 Mac）：挂一个刻意的几何回写环，给布局压力场景的检测器自检
    let geometryLoop: Bool
    /// `-CuePadHeaderCycle YES`（配录屏）就绪后来回走：滑去看历史（让开）→ 点顶上唤出 → 再滑（让开）→ 回到最新（回来），每步 1.5 秒
    let headerCycle: Bool
    /// `-CuePadHeaderHidden YES`、`-CuePadHeaderCycle YES`（iOS，配 session）：会话页顶那一排让开、来回让开与回来
    let headerHidden: Bool
    /// `-CuePadHelpOpen YES`：页顶与导航栏里的问号一出现就点开说明
    let helpOpen: Bool
    /// `-CuePadHighContrast YES`：整个窗口按增强对比度画
    let highContrast: Bool
    /// `-CuePadLargestType YES`：整个窗口按最大的辅助字号画
    let largestType: Bool
    /// `-CuePadLivePreview <地址>|blank`（配 session 画面）：左边会话的活预览开在右半、载入这个地址；blank 是刚点开、还没有地址的样子（只 Mac）。
    /// 手机、iPad 上会话所在的 Mac 由本进程里的替身扮（`DebugScene+LivePhone`），地址是这台 Mac 回环上的服务，经真的隧道载入；手机铺满一页
    let livePreview: String?
    /// `-CuePadLiveCycle YES`（手机、iPad，配 `-CuePadLivePreview` 录屏）：就绪后每 2.5 秒开合一次活预览
    let liveCycle: Bool
    /// `-CuePadLiveApart YES`（手机、iPad，配 `-CuePadLivePreview`）：替身 Mac 报一个手机不在的网段，预览停在"和 Mac 不在同一个网络"
    let liveApart: Bool
    /// `-CuePadLiveViewport phone`（配 `-CuePadLivePreview`）：活预览起在手机宽那一档；`window`：放大到整个窗口（`Workspace.liveFill`），`remote`（只 Mac）是手机用 UU 远程看着时的样子（页面跟着放大）
    let liveViewport: String?
    /// `-CuePadLivePick <CSS 选择器>`（配 `-CuePadLivePreview <地址>`）：页面载完后开着点选、高亮停在这个元素上（后台截图里指针进不来）
    let livePick: String?
    /// `-CuePadLivePickCommit YES`（配 `-CuePadLivePick`）：接着点下去，元素挂进回复框
    let livePickCommit: Bool
    /// `-CuePadSessionDirectory <绝对路径>`（仅 Mac，演示库）：演示会话 atlas 的工作目录，在里面起的开发服务活预览认得出（`LiveServers`）
    let sessionDirectory: String?
    /// `-CuePadBesideShare <0–1>`（配 `-CuePadBeside` 或 `-CuePadLivePreview`）：右边那块占主区的这几成（`Workspace.paneShares`），超出两边最窄的照样卡住；0 是左边最宽，1 是右边最宽
    let besideShare: Double?
    /// `-CuePadMergePreview YES`（配 instruction 画面）：已点过一下"合并进来"、标出会并进来的段
    let mergePreview: Bool
    /// `-CuePadLandscape YES`（iOS、iPad）：由 `xc.sh` 在起实例前把模拟器横过来，App 自己不读；登记在这里是为了不被当成拼错的参数
    let landscape: Bool
    /// `-CuePadModelMenu YES`：模型与思考强度的气泡一出现就打开；iPhone、iPad 上回复框跟着聚焦（工具排只在聚焦时出现）
    let modelMenu: Bool
    /// `-CuePadOnTop YES`（Mac）：主窗口起在所有窗口最前给人看（`xc.sh real`），不接键盘、点一下才激活；不给时排在最后
    let onTop: Bool
    /// `-CuePadNarrowCycle YES`（配录屏）：就绪后走一圈换到进展格、换到项目格、换回进展、再换到项目（中途反向：上一下换段的滑动还没停就点回去）、回 Cue
    let narrowCycle: Bool
    /// `-CuePadNarrowPane projects|progress`（iOS 窄屏）：起在底栏的哪一格
    let narrowPane: String?
    /// `-CuePadOffscreen YES`（仅 Mac）：主窗口放在所有屏幕之外（第一次显示前就放好、不被系统夹回，也不记位置），复现窗口不可见时的布局、测量时不露在桌面上
    let offscreen: Bool
    /// `-CuePadPanelCycle YES`（配 cue 画面录屏）：画面就绪后每 1.5 秒点一下 Cue 页头，开合面板几遍，看动效
    let panelCycle: Bool
    /// `-CuePadQuiet YES`（iOS）：不弹演示会话的前台横幅
    let quiet: Bool
    /// `-CuePadQuotaOpen YES`：额度明细一出现就长开（会话条与手机侧栏底下那排、菜单栏面板）
    let quotaOpen: Bool
    /// `-CuePadReader YES`：提示条当作读屏开着，录读屏下不自动收
    let reader: Bool
    /// `-CuePadReduceMotion YES`：整个窗口按"减弱动态效果"画
    let reduceMotion: Bool
    /// `-CuePadReduceTransparency YES`：整个窗口按"降低透明度"画（玻璃退回实底）
    let reduceTransparency: Bool
    /// `-CuePadRightCycle YES|fast`：同样开合右栏（Cue）
    let rightCycle: String?
    /// `-CuePadScheduleOpen YES`：新定时的几点展开（配 cueschedules、task 画面）
    let scheduleOpen: Bool
    /// `-CuePadSheetEnd YES`：预览页一打开停在底，一屏放不下时与停在顶的那张拼成整份
    let sheetEnd: Bool
    /// `-CuePadShowsDone YES`：已完成列的"更早做完的"一开始就展开
    let showsDone: Bool
    /// `-CuePadRailOpen <项目名,项目名>`：会话条上这几个项目一开始就展开、列出底下的会话
    let railOpen: String?
    /// `-CuePadSidebar hidden`：宽屏会话条藏起（不给是正式版的默认：开着），`drawer`：窗口放不下会话条时拉出它的左缘抽屉、手机拉出侧栏（`-CuePadCue drawer` 同理拉出 Cue 的右缘抽屉）
    let sidebar: String?
    /// `-CuePadSidebarCycle YES`（Mac、iPad 宽屏）：就绪后反复开合会话条（录开合的动效），`fast` 在动画中途反向
    let sidebarCycle: String?
    /// `-CuePadSoftKeyboard YES`（iOS）：模拟器里聚焦也弹出系统键盘
    let softKeyboard: Bool
    /// `-CuePadStepOpen <调用 id>`（配会话画面）：经过里这次调用的那一步一出现就点开
    let stepOpen: String?
    /// `-CuePadStepAgain YES`（手机，配 `-CuePadDemoMac YES -CuePadStepOpen demo-live-3`）：点开的那一步取回详情 3 秒后，atlas 在跑的那一轮又跑一次类型检查，并进这一步
    let stepAgain: Bool
    /// `-CuePadTasksOpen YES`：项目页任务区的"还有 N 条"与"已完成 M"一开始就展开
    let tasksOpen: Bool
    /// `-CuePadToolsOpen YES`：每一轮的经过、子代理名册与 Cue 页折起的醒来记录与经过一开始就全部展开
    let toolsOpen: Bool
    /// `-CuePadTurnCycle YES`（配录屏）：就绪后把这一处的切页来回翻几遍（"更多"里的移到项目、任务气泡的子任务、搜索的范围）
    let turnCycle: Bool
    /// `-CuePadWideHold <毫秒>` 改停多久（如 1500：收窄、展开各滑完一整段）
    let wideHold: Int?
    /// `-CuePadWideReverse <组合>`（仅 Mac）：摆好一种主区组合、就绪后反复在会话条自动藏起的临界宽度上反向（录宽屏跨阈值的滑动，`DebugScene+Wide.swift`）
    let wideReverse: String?
    /// `-CuePadWindowSize 1280x800`：主窗口尺寸（Mac 内容铺满标题栏，即整窗尺寸）
    let windowSize: String?
}
#endif
