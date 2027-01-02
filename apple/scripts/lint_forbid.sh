# lint.sh 的 forbid 规则清单：由 lint.sh source 进来（forbid 的用法在那里），不单独跑。

forbid "等待的转圈用 Spinner（LoopLayer.swift）：全 App 的转圈同一个样子、同一个颜色，交给渲染服务转、App 进程不参与" \
  '\bProgressView\b'
forbid "空态与出错页用 EmptyState，不用系统 ContentUnavailableView：全 App 空态统一成吉祥物加一句现状，品牌一致（a2e5df76）" \
  '\bContentUnavailableView\b'
# 唯一例外：启动失败时还没有窗口能挂 dialog
forbid "Mac 上的确认框用 dialog、浮层用 panel、选文件用 FilePicker（非模态 begin）：runModal 与 NSAlert 把主线程关在嵌套事件循环里，sheet 开关各约 300ms" \
  '\b(runModal|NSAlert)\b' 'App/Sources/macOS/AppDelegate.swift'
forbid "常驻循环动效只用 LoopLayer（Core Animation）：SwiftUI 的 repeatForever 与符号动效每帧在 App 进程里重算，静止的 Agent 页也占约 9% CPU（随值触发一次的 .nonRepeating 不常驻，不算）" \
  '(\brepeatForever\b|(?<!\()\.symbolEffect\((?![^)]*\.nonRepeating\b))'
forbid "动画曲线只用 Motion 的几种（AppGroup/Motion.swift；UIKit 视图上经 Motion.Fade.animate）：另写的是又一套手感，减弱动态效果也各管各的。软糖换拍子（Jelly）是按进度走的编排" \
  '(?:(?:(?<![\w.])|\bAnimation)\.(?:spring|easeOut|easeIn|easeInOut|timingCurve|smooth|snappy|bouncy|interactiveSpring|interpolatingSpring|linear)|\bUIView\.animate)\(' \
  'App/AppGroup/Motion.swift' '**/Theme/Jelly.swift'
forbid "Core Animation 的时长与弹簧参数也只经 Motion（Motion.Glide.timing、Motion.Fade.timing 与几档时长）：直接写数是又一套手感，SwiftUI 那条规则看不见它们。常驻的循环（LoopLayer）与开门（OpeningCurtain）是编排，节奏在它们自己那里" \
  '\.(?:duration|stiffness|damping|mass|initialVelocity|settlingDuration|speed)\s*=\s*[\d.]' \
  'App/AppGroup/Motion.swift' '**/Theme/LoopLayer*.swift' '**/Cue/OpeningCurtain.swift'
chat=App/Sources/UI/Shared/Components
FORBID_IN="$chat/Composer.swift $chat/Fold.swift $chat/RoundProcess.swift $chat/StepRow.swift App/Sources/UI/Shared/Cue/CueNoteLog.swift" forbid "对话里推着气泡走的用 Motion.glide：与滑动同一条曲线，没有弹簧的尾巴" \
  '\bMotion\.(?:nudge|travel)\b'
forbid "减弱动态效果只问 Motion.reduced（AppGroup/Motion.swift），挪动的动画自己已经看过它、调用处不用判断：各处直接问系统的话，验收开关（-CuePadReduceMotion）管不到，漏问了也看不出来" \
  '\b(?:accessibilityReduceMotion|isReduceMotionEnabled|accessibilityDisplayShouldReduceMotion)\b' \
  'App/AppGroup/ReduceMotion.swift'
forbid "自定义转场的 body 写成 nonisolated func：协议标的是主线程，iOS 上 SwiftUI 却在渲染线程求值，body 继承来的主线程隔离让里面的闭包一调就崩；只在类型上写 nonisolated 不够（理由在 BoardFlight.swift 的 board）" \
  '(?<!nonisolated )func body\(content: Content, phase: TransitionPhase\)'
# 例外：实时活动的视图画完就被系统存档，LiveText 的定时重画不会跑，只有系统时间文本自己走
forbid "按时刻换字的文字用 LiveText（Moments.swift，不用系统时间文本的原因在它的注释里）" \
  '\.currentDate\b' \
  'App/Widget/CueActivityViews.swift'
forbid "不用 DispatchQueue.main.asyncAfter：它取消不了。等事件用通知序列或 NextFrame，真要定时用可取消的 Task.sleep" \
  'DispatchQueue\.main\.asyncAfter'
forbid "不访问 NSTextView/UITextView 的 layoutManager：访问一次就把视图永久降级到 TextKit 1，用 textLayoutManager" \
  '\.layoutManager\b'
forbid "iOS 上不进读屏用 readerHidden（ReaderHidden.swift），按条件的与一直藏的都是：accessibilityHidden 只在显式无障碍容器里生效，直接挂在栈里或自己收成元素再挂，旁白照样念到（模拟器旁白实测：拍板卡图下的说明、回复框后面接点按的空层都念了，#67）；Mac 的无障碍树藏得住，Mac 独有文件不限；已合并成一个元素里的那句（按钮的标签、children: .combine）直接写，行尾注释以「合并」开头说明（容器会把它挡在合并外）" \
  '\.accessibilityHidden\((?!false\))(?!.*//\s*合并)' '**/macOS/**' '**/*+macOS.swift' '**/*+Mac.swift'
forbid "按名字取图用 Image(decorative:)，或经 Icon、BrandMark：Image(\"名字\") 拿资源名当读屏标签，旁白念出 cue.plus、cue.waiting（#67）；意思由所在控件的标签说" \
  '\bImage\(\s*"'
forbid "查问题时加的 NSLog、print、_printChanges 提交前删：要留的日志写 Logger(category:)，调试专用的输出放 UI/Debug" \
  '(?<![\w.])(NSLog|print)\(|\b_printChanges\(' 'App/Sources/UI/Debug/**' '**/Tests/**'
forbid "产品代码不写 #if DEBUG，经 DebugHooks 碰调试画面：两种构建的分叉收在 DebugHooks 一处（Release 里钩子什么都不做）；调试代码放 App/Sources/UI/Debug，Kit 里只给调试用的整个文件包起来（演示数据 Seed.swift、演示的在线会话 DemoSession.swift、同步测量的断网开关 CloudOutage.swift 与模拟云 SharedCloud.swift、SimulatedCloud.swift）" \
  '^\s*#(?:if|elseif)\b.*\bDEBUG\b' 'App/Sources/UI/Debug/**' '**/CueStore/Seed.swift' '**/CueBridge/DemoSession.swift' '**/CueSync/CloudOutage.swift' '**/CueSync/SharedCloud*.swift' '**/CueSync/SimulatedCloud.swift'
forbid "输入框经 Workspace.speak 同步取走草稿；消息落库经 AppServices.recordSpeech，语音身份原子复核只在 CueStore+VoiceRecovery；同一去处共用发送顺序，界面不等上传与执行结果" \
  '(\baddCueMessage\(\s*\.you\b|\bstore\.(requestDelivery|speak)\()' 'App/Sources/Services/AppServices+Speaking.swift' '**/CueAgent/CueTools+Say.swift' '**/Tests/**' 'App/Sources/UI/Debug/**'
forbid "界面上请求到哪了只读 Speech.trip（含超时与本机同步不通）：直接看请求的原始状态会长出第二套状态机，超时与断网时说法对不上" \
  '\.isOpen\b|\.status\s*[!=]=\s*\.known\(\.(?:pending|executing|succeeded|failed)\)|\.status\.known\b' \
  'App/Sources/[!U]*/**' 'App/Sources/UI/Debug/**' 'App/Tests/**' 'CuePadKit/**'
forbid "一行里用“·”隔开几段的字只经 Dotted 或 Dot（Atoms.swift）：屏幕写“·”、读屏读逗号；直接拼的分隔点读屏会念出来" \
  '(?: · |Text\("·"\))' 'App/AppGroup/Dotted.swift' '**/Components/Atoms.swift' 'App/Sources/UI/Debug/**' 'App/Tests/**' 'CuePadKit/**'
forbid "你说出去的话用 SpeechBubble 画（状态只从记录推出，见 Speech）；UserBubble 只给已进对话的话（会话对话与近况）" \
  '\bUserBubble\s*\(' '**/Components/Bubbles.swift' '**/Components/SpeechBubble.swift' '**/Components/Conversation.swift' '**/Components/ConversationBlocks.swift'
# 例外：小组件与实时活动（扩展里没有 PressStyle）；输入框里图片角上的移除（压在图片的暗底上，不铺悬停底）
forbid "自绘的可点控件用 PressStyle（按种类 Press）或 RowStyle，不用 .plain/.borderless：Mac 的悬停淡底与按下只在这两处，用了 plain 指针过去没有回应" \
  'buttonStyle\(\.(?:plain|borderless)\)' 'App/Sources/UI/iOS/**' '**/*+iOS.swift' 'App/Widget/**' '**/Components/Composer+Attachments.swift'
FORBID_IN=CuePadKit/Sources/CueSync forbid "同步里登记等待者、以后再答复的只用 Promise（SyncGeneration.swift），本代里的等待经 SyncGeneration.value：各写各的续体表会再长出各自认不认 stop、取消的那一套；把系统回调接成 async 的（读、传 iCloud 文件）例外" \
  '\bwith(?:Checked|Unsafe)(?:Throwing)?Continuation\b' \
  'CuePadKit/Sources/CueSync/SyncGeneration.swift' 'CuePadKit/Sources/CueSync/CloudDatabase+Files.swift'

# 业务规则只进 Services：UI 里给 AppServices 加方法，规则就散进了界面（界面的 Workspace 方法调 Services，不替它长方法）；AppServices.StartupIssue 这类嵌套类型的扩展不算
FORBID_IN=App/Sources/UI forbid "UI 下不写 extension AppServices：业务规则放 App/Sources/Services（AppServices+….swift），界面只调它" \
  '\bextension AppServices\b(?!\.)'
# 拼装写法（一个个字段传）是演示与测试图方便的；真实写入只经 SessionSnapshot 的 update(_:)。参数可能换行，所以跨行认
FORBID_U=1 forbid "生产代码不调 StateRecorder.update(sessionID: …)：它只给 UI/Debug 与测试拼状态用；真实会话的状态经 SessionMirror 产出 SessionSnapshot，再 update(_:)" \
  '(?<!func )\bupdate\(\s*sessionID:' 'App/Sources/UI/Debug/**' '**/Tests/**'
FORBID_IN="CuePadKit/Sources/CueStore App/Sources/Services/AppServices+Cleanup.swift" forbid "附件文件与资料库不按文件时刻定去留：拷贝、还原、同步会改写或带走时刻，按时刻猜「刚存的」曾删掉写者还没提交引用的文件（#102）。谁还要它只看库里的记录与引用、运行的持有（AttachmentRun 的锁）与草稿" \
  '\b(?:(?:(?:content|attribute)ModificationDate|contentAccessDate|creationDate|modificationDate|addedToDirectoryDate)(?:Key)?|st_[acmb]tim(?:e|espec)\w*|storedBefore)\b' '**/AttachmentCache.swift'
# 放行的测试只读或只写测试自己的：只读真实凭据（EvalBrain）、固定版本 Agent 的下载缓存（PinnedAgent）
forbid "家目录只经 UserHome（CueStore）取：读写各家 Agent 的走 AgentPaths（userHome、expanding，认环境给的 HOME，隔离实例与测试换得掉）；确要真实家目录的（显示 ~/…、展开用户写的 ~、缺省位置）用 UserHome。直接取绕过隔离，会读写真实的 ~/.claude、~/.pi" \
  '(\bhomeDirectoryForCurrentUser\b|\bNSHomeDirectory(?:ForUser)?\b|\bhomeDirectory\(forUser|\.homeDirectory\b|\b(?:expanding|abbreviatingWith)TildeInPath\b|getenv\("HOME"\)|processInfo\.environment\["HOME"\])' \
  '**/CueStore/UserHome.swift' '**/EvalBrain.swift' '**/PinnedAgent.swift'

FORBID_U=1 forbid "通知先订再消费：任务外先 let 流，任务里 for await 它。for await 那行才订，此前发的就丢了；不怕丢的行尾写「// 晚订：理由」" \
  'for (?:try )?await\b[^{]*?\bin [^{]*?\.notifications\(named:(?!.*// 晚订：)'
forbid "不设“⋯”钮：这一页那样东西自己的操作（改名、置顶、删除）点标题出，常用的直接摆成钮；收进“⋯”的东西没人找得到，也看不出哪些常用（被改回过两次）" \
  '\bImage\(\.more\)|\bicon:\s*\.more\b'
forbid "输入框的占位字是四五个字的动宾短语（“补一句”“写下任务”），不带标点后的说明、不解释机制：能不能空着由提交钮亮不亮说" \
  '\bprompt:\s*"(?:[^"\\]*[：，。；（][^"\\]*|[^"\\]{9,})"' 'App/Sources/UI/Debug/**' '**/Tests/**'
forbid "可选中的文字用 selectable()、alwaysSelectable()（Selectable.swift）：SwiftUI 按环境里的 tint 画选区，直接写 textSelection 的选区是根上的墨色，和输入框的强调色不一样" \
  '\.textSelection\(' '**/Components/Selectable.swift'
# 例外：系统弹窗（alert）里只认系统输入框，它的颜色由 UIKit 那条管（IOSAppDelegate）
forbid "系统输入框用 Field（Components/Field.swift）：直接写 TextField 的选区是根上的墨色（看着像没拿到键盘），占位字是系统灰" \
  '(?<![\w.])(TextField|SecureField)\(' '**/Components/Field.swift' '**/Components/Dialog+iOS.swift' 'App/Sources/UI/Debug/**'
FORBID_IN="CuePadKit/Sources/CueAgent CuePadKit/Sources/CueStore" forbid "Cue 看到的字（工具结果、信封、出错）与交回里任务卡的名字只经 CueStore.label(of:)（CueTools.quoted）：名字只在 TaskName 一处推导，宿主补的空任务没有标题、名字随会话，直接写 heading 就成了「」" \
  '(?:\\\(|[(:,]\s*)(?:[$\w]+\.)+heading\s*[),]'
FORBID_IN=App/Tests forbid "等 Cue 这一轮做完用 roundDone()（CueHostTests+Rig.swift），不等库里写着歇着：开工后才写进库，机器忙时读到的还是开工前那次歇着，用例就抢跑（#187）。验库里写成了歇着的，直接 #expect(try await …)" \
  '(?<![\w.])(?<!#expect\(try await )(?:\w+\.)*cueState\(\)\?\.state\s*==\s*\.known\(\.settled\)'
forbid "页里借用的控制器继承 PagePart（iOS/PagePart.swift）：系统会挑中窗口里任意一个子控制器来问状态栏的深浅，直接继承 UIViewController 的替整屏答了默认值，黑字压在天上" \
  '\bclass \w+: UIViewController\b' '**/iOS/PagePart.swift' 'App/ShareExtension/**'
# 两种回调都是 QuartzCore 握着 CA::Transaction::transaction_lock 叫的（CA::Layer::begin_change、end_change）；排版、显示、动画收尾、事务收尾的回调不握
forbid "不对图层做 KVO，也不写图层的 action(for:forKey:)、action(forKey:)：系统叫它们时握着 Core Animation 全进程的那把锁，里面一改界面在观察的值就要等 SwiftUI 的锁，而 SwiftUI 的渲染线程正握着它等这一把，两边互等、整个 App 卡死（拖着对话卡死过）。观察视图自己（scroll.observe(\.bounds)，改完放了锁才通知），大小变了在 layoutSubviews 里认，动画用 CATransaction.setDisableActions 关" \
  '(?:\b\w*[lL]ayer(?:\(\))?[!?]?\s*\.(?:observe\(\s*\\|publisher\(for:|addObserver\()|\.(?:observe|publisher)\((?:for:\s*)?\\\w*\.(?:\w+[!?]?\.)*\w*[lL]ayer[!?]?\.|\bfunc action\((?:for \w+: CALayer|forKey\b))'
