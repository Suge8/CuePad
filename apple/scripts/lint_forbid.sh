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
forbid "玻璃只经 glass(in:)（Surfaces.swift），圆钮用 glassCircle()：系统的 .glass 按钮样式垫不进衬色" \
  '(?:\.glassEffect\(|\.buttonStyle\(\.glass)' '**/Theme/Surfaces.swift'
forbid "玻璃只挂在内容本身上（content.glass(in:)），不挂在空背景、空形状上（Color.clear、Rectangle() 这类再 .glass）：玻璃容器（GlassEffectContainer）把挂在空东西上的玻璃合成到同一层、画在旁边的字上面，名牌的字就这样被盖住过" \
  '(?:\bColor\.\w+|\b(?:Rectangle|RoundedRectangle|UnevenRoundedRectangle|ConcentricRectangle|Capsule|Circle|Ellipse|EmptyView|Spacer)\([^)]*\))(?:\s*\.\w+\([^()]*(?:\([^()]*\)[^()]*)*\))*\s*\.glass(?:Effect)?\('
forbid "产品代码不写 #if DEBUG，经 DebugHooks 碰调试画面：两种构建的分叉收在 DebugHooks 一处（Release 里钩子什么都不做）；调试代码放 App/Sources/UI/Debug，Kit 里只给调试用的整个文件包起来（演示数据 Seed.swift、演示的在线会话 DemoSession.swift、同步测量的断网开关 CloudOutage.swift 与模拟云 SharedCloud.swift、SimulatedCloud.swift）" \
  '^\s*#(?:if|elseif)\b.*\bDEBUG\b' 'App/Sources/UI/Debug/**' '**/CueStore/Seed.swift' '**/CueBridge/DemoSession.swift' '**/CueSync/CloudOutage.swift' '**/CueSync/SharedCloud.swift' '**/CueSync/SimulatedCloud.swift'
forbid "圆角只用 Radius 的几档（AppGroup/Radius.swift，按东西的种类分：chip、block、card、sheet、field）：各处自写的数是又一套手感，新东西先问它是哪一类；嵌在容器里的块用 Radius.nested 同心；胶囊与圆写 .capsule、.circle，不写半高" \
  '(?:\b[A-Za-z]*[cC]ornerRadius:\s*[\d.]|\b(?:topLeading|bottomLeading|bottomTrailing|topTrailing|top|bottom|leading|trailing)Radius:\s*[\d.]|\b(?:xRadius|yRadius|cornerWidth|cornerHeight):\s*[\d.]|\b\w*[rR]adius(?::\s*CGFloat)?\s*=\s*[1-9.])' \
  'CuePadKit/Tests/**'
# 例外：Debug 里演示用的别家界面（预发页、登录页、手机截图）有它们自己的字号；灵动岛的字号在扩展里（扩展没有 Typography）
forbid "字号只经 Typography（文字，Theme/Typography.swift）与 Glyph（图标，Theme/Glyph.swift）的几档，Theme 以外不写 .system(size: 数) 与 ofSize:、pointSize: 的数：各处自写的字号是又一套层级，新东西先问它是正文、说明还是哪一档图标；确要新档就在那两处按用途加一个" \
  '(?:\.system\(size:\s*[\d.]|\b(?:ofSize|pointSize):\s*[\d.])' \
  '**/Theme/**' 'App/Sources/UI/Debug/**' '**/Tests/**' 'App/Widget/IslandType.swift'
FORBID_IN=App/Sources forbid "字重与等宽数字只在 Typography（文字）与 Glyph（图标）：界面字只有常规与粗两档（Typography.Weight，圆体-简只有这两档），要粗的用角色的粗体（Typography.bodyBold…），字体由外面给的一段用 .emphasis；调用处写的中、半粗在中文里落到同一个粗、英文里又各是一档。圆体-简没有等宽数字，界面字的等宽数字在 Typography.ui 里一次给，调用处不写 .monospacedDigit()" \
  '(?:\.weight\(|\.fontWeight\(|\.system\([^)]*\bweight:|\.monospacedDigit\(\)|\.bold\()' \
  '**/Theme/Typography*.swift' '**/Theme/Glyph.swift' 'App/Sources/UI/Debug/**'
forbid "字体名称只在 Typography 选择：界面与编辑器复用同一角色，让系统按文字选择中英文字形，不在单个组件强制中文字体" \
  '(?:\b(?:CueFont|NSFont|UIFont)\(name:|\bFont\.custom\(|\.font\(\s*\.custom\()' \
  'App/Sources/UI/Debug/**' '**/Tests/**'
forbid "额外行距只在 Typography 定义：输入、发送后的气泡、正文与测高复用同一阅读角色；紧凑文字按角色取值，不在组件里另写一套" \
  '(?:(?:\.lineSpacing\(\s*|\blineSpacing:\s*|\.lineSpacing\s*=\s*)(?:[1-9]|0\.\d*[1-9]))' \
  'App/Sources/UI/Debug/**' '**/Tests/**'
# 例外的栏头、思考轨道不是按钮
FORBID_U=1 forbid "圆钮、胶囊钮在画出它的那一处说 pressFace，悬停照它；外面补的点按框写 contentShape(.interaction, .rect)，不然盖掉它" \
  '(?:(?<!pressFace\(\.circle\))\.contentShape\(\.(?:circle|capsule)\)|\.pressFace\(.*\)(?:\s*[.#].*)*?\s*\.contentShape\(\.rect\))' '**/Theme/Surfaces.swift' '**/FloatingHeader.swift' '**/ModelPick.swift' 'App/Sources/UI/Debug/**'
forbid "投影只经 elevation 的几档（Theme/Surfaces.swift 的 Elevation，按浮多高分：hover、lifted、panel）：各处自写的半径与偏移是又一套手感，颜色随外观由色板给" \
  '\.shadow\(' '**/Theme/**' 'App/Sources/UI/Debug/**' '**/Tests/**'
forbid "字号只经 Typography 的角色与 Glyph，不写系统文字样式（.caption、.footnote、Font.subheadline…）：它们编进 Mac 是系统的小号（.caption、.footnote 10 点），低于 Mac 的 12 点下限；iOS 缺的角色在 Typography 里按用途加。扩展（Widget）里没有 Typography，例外" \
  '(?:\.font\(\s*\.(?:body|headline|subheadline|caption2?|footnote|callout|title[23]?|largeTitle)\b|\bFont\.(?:body|headline|subheadline|caption2?|footnote|callout|title[23]?|largeTitle)\b|\.system\(\.(?:body|headline|subheadline|caption2?|footnote|callout|title[23]?|largeTitle)\b)' \
  '**/Theme/**' 'App/Sources/UI/Debug/**' '**/Tests/**' 'App/Widget/**'
forbid "小东西冒出来、收回去用 Motion.pop（AppGroup/Motion.swift）：从 0.9 长到原大并淡入，减弱动态效果时只淡；各处写的 .scale 起点不一（0、0.6），从 0 长读作跳出来" \
  '(?:\.transition\(\s*|\bAnyTransition)\.scale\b'
FORBID_IN=App/Sources forbid "从控件弹出的说明、明细与小表单用 bubble(_:)，不用系统 popover：Mac 上它另起一扇窗，第一次弹 85～113ms，开着时主窗口的快捷键不响应；两端的气泡同一个样子" \
  '\.popover\('
forbid "色值只在色板（AppGroup/Palette.swift）：界面取 palette 的令牌，新颜色先进色板、定语义名与浅深两档，一样东西只有一份颜色" \
  '\b(?:Color|UIColor|NSColor|CGColor)\(\s*(?:hex|red|white|hue|srgbRed|calibratedRed|displayP3Red|deviceRed|calibratedWhite)\s*:' \
  'App/AppGroup/Palette.swift' 'App/Sources/UI/Debug/**' '**/Tests/**'
# 例外：Cue 立体小人的着色（FigureLook）是美术资产，同 Cue 页全身像的图，白天、夜里各一套，不进色板
forbid "按 0–255 拆通道写的颜色（r / 255、SIMD3(…) / 255）同样只在色板：换个写法也是又一份颜色" \
  '/\s*255(?:\.0)?\b' \
  'App/AppGroup/Palette.swift' '**/Figure/FigureLook.swift' 'App/Sources/UI/Debug/**' '**/Tests/**'
forbid "不用系统色与系统灰（.secondary、.gray、NSColor.labelColor…）：冷灰与系统蓝和纸墨并排是两套颜色；次要字用 palette.ink2、辅助字 ink3、浅底 fill" \
  '(?<![\w.])(?:Color\.|\.)(?:white|gray|grey|red|green|blue|orange|yellow|purple|pink|mint|teal|cyan|indigo|brown|accentColor)\b(?!\s*:)|\b(?:UIColor|NSColor)\.(?!clear\b)[a-z]\w*|(?:foregroundStyle|AnyShapeStyle|\.background|\.fill|\.tint)\(\s*\.(?:primary|secondary|tertiary|quaternary|quinary)\b|\.(?:secondary|tertiary|quaternary|quinary)\.opacity' \
  'App/AppGroup/Palette.swift' 'App/Sources/UI/Debug/**' '**/Tests/**' '**/Components/Field.swift'
forbid "不在界面里给颜色叠透明度：每处各写一个透明度就多出一档颜色。用色板里现成的档（ink2、ink3、hair、fill、track、selection、wash…），没有就进色板加一个；渐变的透明端写 .opacity(0)" \
  '(?:palette\.\w+|Color\.\w+|\.black|\.white)(?:\([^()]*\))?\.opacity\((?!0\))' \
  'App/AppGroup/Palette.swift' 'App/Sources/UI/Debug/**'
forbid "图标只经 Icon（Theme/Icon.swift）按意思取自家墨块符号（design/tools/cue-symbols.py 生成），不用系统符号：哪个意思画成哪个符号只在那里写一处，缺哪个就在生成器里画、在 Icon 里加一个意思。用 Image(.名)、Label(_:icon:)、Button(_:icon:)、Menu(_:icon:)、Icon.platformImage；出错是 .failure、等你是 .waiting。扩展里没有 Icon，经 StateSymbol" \
  '\b(?:systemName|systemImage|systemSymbolName)\b|\b(?:Image|UIImage|NSImage)\((?:named:\s*|symbolName:\s*)?"cue\.'
forbid "输入框经 Workspace.speak 同步取走草稿；消息落库经 AppServices.recordSpeech，语音身份原子复核只在 CueStore+VoiceRecovery；同一去处共用发送顺序，界面不等上传与执行结果" \
  '(\baddCueMessage\(\s*\.you\b|\bstore\.(requestDelivery|speak)\()' 'App/Sources/Services/AppServices+Speaking.swift' '**/CueAgent/CueTools+Say.swift' '**/Tests/**' 'App/Sources/UI/Debug/**'
forbid "界面上请求到哪了只读 Speech.trip（发送中、已送达、没能送达，含超时与本机同步不通）：直接看请求的原始状态会长出第二套状态机，超时与断网时说法对不上" \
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
FORBID_IN="CuePadKit/Sources/CueStore App/Sources/Services/AppServices+StrayFiles.swift" forbid "附件文件与资料库不按文件时刻定去留：拷贝、还原、同步会改写或带走时刻，按时刻猜「刚存的」曾删掉写者还没提交引用的文件（#102）。谁还要它只看库里的记录与引用、运行的持有（AttachmentRun 的锁）与草稿" \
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
