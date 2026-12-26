#if DEBUG
import SwiftUI
import CueStore

/// 视觉验收与测量用的启动参数（只在 Debug 构建读取，配合 `CUEPAD_LIBRARY_DIR` 使用隔离资料库），从参数域（`-CuePadScene shelf` 这类）一次解出：
/// 键 = `-CuePad` + 字段名（大小写不论）；没给：Bool 为 false、数为 0、可选为 nil。字段注释就是登记表；加参数只在这里（或分组）加一个字段。
/// 设置项可在参数域覆盖：`-theme dark`（不在这里）。
nonisolated struct DebugArgs: Decodable {
    /// `-CuePadActsAs development|stranger`（仅 Mac）：隔离库当作本机构建的开发库来定碰不碰真实世界：development 照真的找这台装没装正式版
    let actsAs: ActsAs?
    /// `-CuePadAgentHome <目录>`（仅 Mac）：Agent 当作装在这个家目录里，给空目录是一家都没装，点安装真跑官方脚本装进它
    let agentHome: URL?
    /// `-CuePadAgentLibrary clean|agents-map`：技能与规则的演示文件摆成整理好的样子（默认是该整理的样子）；agents-map 是 ~/.agents 当仓库用的样子（仅 Mac）：
    /// 它的 AGENTS.md 是一份目录地图，Pi 自己写了全局规则，Claude Code 没有，Codex 的是空文件
    let agentLibrary: String?
    let alertStatus: String?
    /// `-CuePadApprovals YES|one|text|always|many|single|long|several|confirm`（配 `-CuePadDemo YES -CuePadDemoMac YES`）：approvals 会话挂着两条连着的批准、只一条、一道文字题、只给总是允许的一条、一道能选几项的题、带说明的单选、选项很长的、一次两题、是否题（`DebugScene+Approvals.swift`）
    let approvals: String?
    /// `-CuePadApprovalsDraft <文字>`（配 `-CuePadApprovals`）：批准出现前回复框里已写着这句
    let approvalsDraft: String?
    /// `-CuePadApprovalsDelay <秒>`、`-CuePadApprovalsGap <秒>`（配 `-CuePadApprovals YES`）：第一条晚到、两条之间隔一阵（`DebugScene+Approvals.swift`）
    let approvalsDelay: Double
    let approvalsGap: Double
    /// `-CuePadApprovalsRound <秒>`（配 `-CuePadApprovals YES`）：第二条在同一轮里模型再回一次后才来（`DebugScene+Approvals.swift`）
    let approvalsRound: Double
    /// `-CuePadAllKinds YES|<批数>`（配 `-CuePadDemo YES -CuePadScene session -CuePadSession scratch`）：scratch 会话里发每种类型各一份的交付物、一个 3D 模型与一张"下载中"，两份一批
    let allKinds: String?
    /// `-CuePadAtlas <WorkState>`：atlas 会话此刻的状态
    let atlas: String?
    /// `-CuePadAtlasTitle <名>`：atlas 会话的名字
    let atlasTitle: String?
    /// `-CuePadAwayAfter <秒>`：就绪后这么久离开 Cue 页，你说一句去睡了、Cue 接着说一夜的那几句，再回来
    let awayAfter: Double
    /// `-CuePadBusyBoard YES`（配 tasks 画面与 `-CuePadDemo YES`）：推进中里再放几件 Agent 正在多步推进的任务
    let busyBoard: Bool
    /// `-CuePadCanvasSteps YES`（配 progress、task 画面）：待办里一件写了正文、有三个子任务的任务，看任务气泡的正文与子任务
    let canvasSteps: Bool
    /// `-CuePadCard <正文开头>`：editor 画面打开哪张卡
    let card: String?
    /// `-CuePadCatalogFailure YES`：项目目录读取直接报错（重试也一样），核对读取失败画面
    let catalogFailure: String?
    /// `-CuePadCloudKit YES`：隔离库也连 iCloud 开发环境（Mac：同步测量，要开发环境签名；iOS 模拟器：真云验收，`xc.sh fleet up --real`）
    let cloudKit: Bool
    /// `-CuePadExposure YES`：脚本起的实例也跟窗口看不看得见走（`ViewerKeeper.followExposure`）：被盖满、最小化、藏起时页里的订阅与常驻动效照正式版那样停。量这几种状态的开销用
    let exposure: Bool
    /// `-CuePadComposer <cards|attachments|lines|slash|mention>`（配 session、newsession 画面，iOS 与 Mac）：输入框出现时 cards 打开选卡片面板，slash 写进 "/re" 弹出斜杠命令面板
    let composer: String?
    /// `-CuePadComposerNotice YES`（配 session、atlas）：每隔三秒显示一条命令进度与一条配置失败，1.5 秒后撤回，循环验收两行说明进出时的贴底布局
    let composerNotice: Bool
    /// `-CuePadConnected YES`：agentsetup 先把几家 Agent 接进隔离目录
    let connected: Bool
    /// `-CuePadCrashSheet YES`（配 `-CuePadSampleCrash YES`）：直接打开诊断摘要，导出的摘要写在库目录的 summary.txt
    let crashSheet: Bool
    /// `-CuePadCrowd <个数>`：默认项目里再写这么多条都在工作的会话（`DebugScene+Crowd.swift`）
    let crowd: Int
    /// `-CuePadCue shut`：收起右边的 Cue
    let cue: String?
    /// `-CuePadDemo YES`：库为空（只有默认项目）时写入演示数据
    let demo: Bool
    /// `-CuePadDemoMac YES`：演示库里一台会回话的"demo-mac"
    let demoMac: Bool
    /// `-CuePadDiagnosticsEvery <秒>`（Mac）：隔多久收一次各设备经 iCloud 送来的诊断（默认 `DiagnosticInbox.interval`；xc.sh fleet 验收时调短）
    let diagnosticsEvery: Double?
    /// `-CuePadExtensionLibrary <隔离目录>`：扩展预览只读这里的快照，不受主 App 同时重写派生缓存影响
    let extensionLibrary: String?
    /// `-CuePadFileArrives <秒>`（配 `-CuePadFiles YES`）：过这么久那份还在 iCloud 的文件下载、落地
    let fileArrives: Double
    /// `-CuePadFiles YES`：默认项目里写一条带附件的灵感「交接材料」，`-CuePadFileArrives <秒>` 演示那份还在 iCloud 的文件下载、落地
    let files: Bool
    /// `-CuePadFolder <路径>`：建一个以文件夹命名、绑着它的项目（已有同名的改绑到它）
    let folder: String?
    /// `-CuePadHost <名>`：同一台机器上开两个隔离实例当两台 Mac（同步测量）
    let host: String?
    /// `-CuePadInspiration YES`：默认项目的混排样张，配 `-CuePadCard #` 打开
    let inspiration: Bool
    /// `-CuePadLaunch YES`（配 newsession 画面）：已经替你在圆桌发出一条会话（看送达中）
    let launch: Bool
    /// `-CuePadLaunchArt <目录>`：把 iOS 启动图（Cue 连字标，开门前那一幕）按 2x、3x 写成 launch-stage@2x.png、@3x.png 放进目录，拷进 `LaunchStage` 换掉
    let launchArt: String?
    /// `-CuePadWidgetArt <目录>`（iOS）：把小组件的天（Cue 页那张天，四个时段 × 方、扁两种）按网点抖好、一格一像素写成 widget-sky-<时段>-<square|wide>.png 放进目录，拷进 `WidgetArt` 换掉
    let widgetArt: String?
    /// `-CuePadLibraryTab skills`：技能与规则页一打开在技能那一段
    let libraryTab: String?
    /// `-CuePadLiveActivity YES`：隔离库下也开真的实时活动（配 `-CuePadDemo YES`，演示库里有推进中与等你），验收灵动岛；`xc.sh shot ios` 带它时拍系统的岛（收起与长按展开）
    let liveActivity: Bool
    /// `-CuePadLongChat YES`：演示对话前面多 110 轮更早的来回（比 Cue 页读得到的 `CueThread.limit` 条多：来一句新的，最早那条就掉出去，同真实库）（看 Cue 页往上翻与回到上一条你说的）
    let longChat: Bool
    /// `-CuePadLongChatMessages <条数>`（默认 600，配 `-CuePadLongChat YES`）：长对话会话 marathon 里写多少条消息（两条一轮），量打开、上翻、出字随条数怎么涨
    let longChatMessages: Int?
    /// `-CuePadDepartures YES`（配 `-CuePadDemo YES`）：再摆出任务与会话的三种卡：事归档后又对原会话说话的、回收站里会话自己那件没写字的、被有名任务盖住空任务的（`seedDepartures`）
    let departures: Bool
    /// `-CuePadMac agents|bare|signedout`：库里写下一台 Mac「MacBook Pro」，接了 Claude Code 与 Codex，或一家都没接（bare），
    /// 或只有当不了 Cue 的 Antigravity 能用、别家都没登录（signedout）
    let mac: String?
    /// `-CuePadManyTasks <条数>`：给 `-CuePadProject` 那个项目再加这么多条待办（没做完的还不到这么多时），量任务多时的项目页（`xc.sh perf ios 3 -CuePadManyTasks 150 -CuePadProject CuePad`）
    let manyTasks: Int
    /// `-CuePadNetworkDown <秒>`（配 `-CuePadSharedCloud`）：起来后这么久当没网，到点网络回来：连云的请求以没有网络失败、路径监视器报没网（`CloudOutage` 的 path）。
    /// 门铃不经它，配 `-CuePadRelayDown YES` 才同真断网（`xc.sh fleet up mac -- -CuePadRelayDown YES -CuePadNetworkDown 120`）
    let networkDown: Double?
    /// `-CuePadNetworkFile <文件>`（配 `-CuePadSharedCloud`）：跑着时改这台的网络与睡眠，往文件里写一行 `<序号> <词>`，序号变了就照做（`DebugHooks.followNetworkFile`）：
    /// down 断网（连云的失败、路径监视器报没网）、up 网回来、unreachable 路径在而连不上 iCloud、reachable 又连上（路径没变过）、
    /// switch 换网（路径变了、一直有网）、sleep 与 wake 给 App 发系统的将睡眠、醒来通知（仅 Mac）。
    /// 门铃不经它：配 `-CuePadRelayPort` 指到自己起的、能掐断的中转
    let networkFile: URL?
    /// `-CuePadNoAsks YES`（配 `-CuePadDemo YES`）：演示库里等你回答的会话都改成歇着、Cue 还没结束的提问都由它撤回（同 Cue 的 withdraw）
    let noAsks: Bool
    /// `-CuePadNoIdeas YES`：`-CuePadProject` 那个项目的灵感都移到回收站，看项目页没有灵感时的空态（改的是库本身，之后的画面也没有这些灵感：配一个新的 `CUEPAD_SHOT_LIBRARY`）
    let noIdeas: Bool
    /// `-CuePadNotifications YES`：隔离库下也要通知权限、发真实的系统通知（两端，规则见 `AlertCenter`）
    let notifications: Bool
    /// `-CuePadNotify YES`：走点锁屏通知的那条路进去
    let notify: Bool
    /// `-CuePadOfferSetup YES`（仅 Mac）：脚本起的实例也像正式版与从 Xcode 直接打开的那样打开时决定弹不弹接入面板（这台没接 Agent、Cue 也没在哪台启用就弹），核对第一次打开与没接好就收起后的下一次
    let offerSetup: Bool
    /// `-CuePadOfflineSeconds <秒>`（默认 6，配 `-CuePadSync offline`）：一开始连不上 iCloud，这么久后恢复
    let offlineSeconds: Double?
    /// `-CuePadOpenPreview <标题或文件名>`：会话页直接打开那张预览
    let openPreview: String?
    /// `-CuePadPasteFile <路径>`：粘贴测量里粘进来的那一大段换成这个文件的内容
    let pasteFile: String?
    /// `-CuePadPhoneVoice <样例>`：手机通话面板样例
    let phoneVoice: String?
    /// `-CuePadPreviewMedia <目录>`（同样配 scratch 会话）：目录里的真文件（大图、视频、多页 PDF）作为一批发进去
    let previewMedia: String?
    /// `-CuePadProject <名称>`：打开该项目
    let project: String?
    /// `-CuePadQuotePreview <标题或文件名>`：回复那张预览
    let quotePreview: String?
    /// `-CuePadSpineOpen YES`（iOS 窄屏，配 cue 画面）：Cue 页左缘的会话条一出现就展开成面板（钉住，同轻点记号后）
    let spineOpen: Bool
    /// `-CuePadReconcileSeconds <秒>`（默认 8，配 `-CuePadSync newmac`）：这么久后带回 Cue 在「Mac Studio」上运行
    let reconcileSeconds: Double?
    /// `-CuePadRelayDown YES`：门铃连到本机一个没人听的口（`DebugRelayDrop.endpoint`），看中转连不上时同步、通话、远看怎么说；
    /// 隔离库本来没有门铃，配 `-CuePadSharedCloud`（`xc.sh fleet up … -- -CuePadRelayDown YES`）才有
    let relayDown: Bool
    /// `-CuePadRelayPort <口>`：门铃连本机这个口上的中转（`relay/server.ts`，或它前面能掐断的转发），不连正式的；同样要配 `-CuePadSharedCloud`
    let relayPort: Int
    /// `-CuePadReplies <N>`：Cue 把歇着的会话留给你回（待回复：会话条与看板的等你组，`seedReplies`）
    let replies: Int
    /// `-CuePadSampleCrash YES`：存几份样例诊断，设置里出现"上次崩溃"；另报两条后台停了的（一条是你在等它干活的，提示里也说）
    let sampleCrash: Bool
    /// `-CuePadSampleCue <秒>`（仅 Mac）：过这么久写一条 Cue 的急事消息，经 Cue 的通知出口发出（隔离库里 Cue 不值班，不会自己推）
    let sampleCue: Double
    /// `-CuePadSettingsBottom YES`：设置页一打开就在最底下（这台 Mac、我的数据）
    let settingsBottom: Bool
    /// `-CuePadErase confirm`：设置里"删除全部数据"那一行展开着确认
    let erase: String?
    /// `-CuePadScene <画面>`：初始画面；画面名与摆法见各画面文件登记在 `DebugScene.entries` 里的那一条
    let scene: String?
    /// `-CuePadSearch <关键词>`：search 画面与卡片选择器（`-CuePadComposer cards`）的预填关键词
    let search: String?
    /// `-CuePadSearchScope sessions`（iOS）：搜索页的会话那一节一打开就列全
    let searchScope: String?
    /// `-CuePadSeed perf`（仅 Mac）：库为空（只有默认项目）时写入性能测量用的大资料库，配合 `-CuePadBench interact`
    let seed: String?
    /// `-CuePadSelect <起点:长度>`：编辑器载入后选中这一段（看选区操作）
    let select: String?
    /// `-CuePadSharedCloud <目录>`（Mac、iPhone、iPad 模拟器都认）：几个隔离实例共用目录里的模拟云（`SharedCloud`：一个 SQLite 文件，延迟模型在 latency.json）当 iCloud，
    /// 同步代码照真的跑，不连 iCloud、不要 iCloud 权限；同步测量（`sync-bench.py`）与多设备验收（`xc.sh fleet`）用
    let sharedCloud: URL?
    /// `-CuePadSession <会话名>`：session 画面整页打开这个演示会话（演示会话的 sessionID 与会话名相同），send 画面与接力、叫醒等驱动也认
    let session: String?
    /// `-CuePadStill YES`（落地页的静图，`design/tools/press-shots.sh`）：手机 Cue 页贴左缘的会话条不画（缩到三百来像素宽时读作漏出来的碎片）
    let still: Bool
    /// `-CuePadSync <noAccount|decide|erased|failed|restricted|conflicts|fullquota>`（erased：别的设备删除了全部数据，等你决定；fullquota：已同步、iCloud 空间满附件停着）：装上报这个状态的同步替身，设置里 iCloud 同步与 Mac 工具栏的同步提示按它显示
    let sync: String?
    /// `-CuePadSyncBench <host|remote>`（配 `-CuePadCloudKit YES` 与各自的 `-CuePadHost`）：同一台 Mac 上两个隔离实例经 CloudKit 开发环境同步
    let syncBench: String?
    /// `-CuePadTask <标题开头>`：task 画面打开那一条任务的气泡，没给是第一条
    let task: String?
    /// `-CuePadLongTask YES`（配 task 画面）：打开的那条任务写一段长正文、挂上十二个子任务，气泡停在滚到一半处，看钉在底下那一排盖住滚过的字
    let longTask: Bool
    /// `-CuePadEditedTask YES`（配 `-CuePadScene task`、`-CuePadTask <有会话在做的一条>`）：交给 Agent 之后正文又接了一段，还没告诉它
    let editedTask: Bool
    /// `-CuePadLaunchFailed YES`（配 task 画面，仅 Mac）：打开的那条任务要开的那一步上一次没开成，看原因写在哪、"开始"换成"重试"；
    /// 配 progress 画面：从输入框开的一条新会话没开成（Mac 回了失败），看看板上为它建的那件任务
    let launchFailed: Bool
    /// `-CuePadLibraryFailure YES`：资料库打不开时停在失败页，页面出来就算就绪（脚本起的实例默认以 1 退出，`DebugHooks.libraryFailed`）：
    /// 拍失败页、走一遍"挪开旧库，从 iCloud 重新下载"
    let libraryFailure: Bool
    /// `-CuePadTaskLines written|changed`：对话末尾 Cue 再说一句关于"导入旧数据"的话（气泡下一行这件活），都看过、页停在最新处
    let taskLines: String?
    /// `-CuePadTidy YES`（配 library 画面，仅 Mac）：画面出来后点一下一键整理，拍整理后的样子
    let tidy: Bool
    /// `-CuePadUpdate checking|latest|unreachable|available|downloading|installing|preparing|failed|waiting|grow`（配 update 与 settings 画面，仅 Mac）：
    /// 更新停在这一步；没给时 update 画面是下好了，settings 画面是已是最新。installing 是点了装、正下着（带进度）；
    /// waiting 是下好后点了更新、两个托管的 Claude Code 会话还在干活；grow 是下 5 秒、准备 3 秒再下好，录它在原处长成
    let update: String?
    /// `-CuePadUpdateOpen YES`（配 update 画面）：更新钮的气泡一出来就开着
    let updateOpen: Bool
    /// `-CuePadVoice mic|<音频文件>|<目录>`：Cue 能听了就开始通话；mic 走麦克风与扬声器（人工验收），文件、目录当你说的话送进上行（无人值守）
    let voice: String?
    /// `-CuePadWebSnapshot <PNG 路径>`：预览网页打开时，用同一套拦截规则另载入一份、把快照存成 PNG
    let webSnapshot: String?

    let phoneVoiceOpts: PhoneVoiceArgs
    let voiceOpts: VoiceArgs
    let syncBenchOpts: SyncBenchArgs
    let inspirationOpts: InspirationArgs
    let quotaOpts: QuotaArgs
    let cueOpts: CueArgs
    let layoutOpts: LayoutArgs
    let driveOpts: DriveArgs
}

extension DebugArgs {
    enum ActsAs: String, Decodable { case development, stranger }
}
#endif
