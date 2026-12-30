# lint_forbid.sh 里只管长相的那几条：玻璃、圆角、字、按压、投影、颜色、图标、排版。由 lint.sh source 进来，不单独跑。

forbid "玻璃只经 glass(in:)（Surfaces.swift），圆钮用 glassCircle()：系统的 .glass 按钮样式垫不进衬色" \
  '(?:\.glassEffect\(|\.buttonStyle\(\.glass)' '**/Theme/Surfaces.swift'
forbid "玻璃只挂在内容本身上（content.glass(in:)），不挂在空背景、空形状上（Color.clear、Rectangle() 这类再 .glass）：玻璃容器（GlassEffectContainer）把挂在空东西上的玻璃合成到同一层、画在旁边的字上面，名牌的字就这样被盖住过" \
  '(?:\bColor\.\w+|\b(?:Rectangle|RoundedRectangle|UnevenRoundedRectangle|ConcentricRectangle|Capsule|Circle|Ellipse|EmptyView|Spacer)\([^)]*\))(?:\s*\.\w+\([^()]*(?:\([^()]*\)[^()]*)*\))*\s*\.glass(?:Effect)?\('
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
forbid "自己写的排版（Layout）量与摆用同一个宽：placeSubviews 里照 proposal 排，不照 bounds 的宽再排一遍。报出去的宽取整过、收窄过，照它再排可能多折一行：画到下面的东西上，能滑到的底也少一截（手机上带六张图的回答压住了他接着说的那句）" \
  '(?:ProposedViewSize\(width:\s*bounds\.width,\s*height:\s*nil\)|\bbounds\.width\s*,\s*(?:\w+:\s*)?subviews\b|\bsubviews\s*,\s*(?:\w+:\s*)?bounds\.width\b)'
