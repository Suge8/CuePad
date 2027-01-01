import { relaySource, securityAdvisory, issues, contributing, yourData } from './links';

export type Lang = 'zh' | 'en';

const zh = {
	lang: 'zh' as Lang,
	htmlLang: 'zh-CN',
	home: '/zh',
	privacyPath: '/zh/privacy',
	switchLabel: 'English',
	meta: {
		title: '在 CuePad 说一句，Cue 替你盯到做完',
		description:
			'Mac、iPhone、iPad 上的原生 Agent 笔记本。对 Cue 说一句，它交给你已经装好的 Claude Code、Codex 等去做，盯到做完，只把要你拿主意的事带回来。'
	},
	nav: { github: 'GitHub', privacy: '隐私' },
	hero: {
		title: ['别再盯着 Agent。', '说一句，Cue 替你盯到做完。'],
		sub: ['CuePad 是 Mac、iPhone、iPad 上的原生 Agent 笔记本。', 'Cue 把事交给你装好的 Claude Code、Codex，只带回要你拿主意的事。'],
		mac: '下载 Mac 版',
		iphone: '加入 iPhone 公测',
		requires: ['需要 macOS 26（Apple 芯片）或 iOS 26。', '免费开源，不用注册。'],
		shot: 'CuePad 的 Mac 主窗口：左边是在等你的事与项目，中间是任务看板，右边是 Cue 的栏'
	},
	film: { play: '播放 30 秒演示', label: '演示：在 iPhone 上对 Cue 说一句，Cue 建任务、派给 Agent、带着证据回报做完，最后在灵动岛和锁屏上看到' },
	how: {
		title: '你说一句，剩下的交给 Cue',
		steps: [
			{
				title: '说一句',
				body: '在 Mac 右边的 Cue 栏里，或者在手机上，打一句、说一句。Cue 把它变成任务，放进对的项目。',
				shot: 'Cue 栏：Cue 汇报一件事做完了，下面是它空闲时看过的几个会话'
			},
			{
				title: 'Cue 派活',
				body: 'Cue 开一个会话，交给你选的那家 Agent。会话跑在你自己的 Mac 上，用你自己的订阅。',
				shot: '会话页：Agent 正在改代码、跑测试，每一步都看得见'
			},
			{
				title: '盯到做完',
				body: '被打断就续上，出错就重试或换模型，额度用完就换一家，或者等重置了接着做。做完了 Cue 查一遍证据，用一两句话告诉你结果。',
				shot: '看板：待办、进行中、等你、已完成四列'
			}
		]
	},
	tiers: {
		title: '放多少权，由你定',
		lead: '每个会话单独一档，随时可换，也可以直接对 Cue 说"交给你"或"你看着办"。',
		label: '交给 Cue 的档位',
		items: [
			{ name: '自己来', gist: '留给你', body: '这是你的会话。Cue 不碰它，只在你要它转话、问进展时开口。' },
			{
				name: 'Cue 推进',
				gist: '不做判断，帮你推进',
				body: 'Cue 只做不用拿主意的事：续上被打断的、重试出错的、换模型、催卡住的子代理。Agent 问你的问题、交回的方案，原样留给你。'
			},
			{
				name: 'Cue 全权',
				gist: '按你的习惯判断，直到做完',
				body: 'Cue 照你的规矩和它记住的偏好，替你定技术方案和取舍。定了就做，依据写在会话里，你回来一眼看得到。'
			}
		],
		alwaysTitle: '哪一档，这些都只有你能定',
		always: '推送和合并、发布和部署、删除文件或数据、动项目以外的东西、超出预算、密码和付款，还有界面长相、配色、文案这些审美取舍。它们出现在"等你"那一栏，点一下就能回答。'
	},
	phone: {
		title: '不开 App，也知道谁在等你',
		body: '灵动岛和锁屏上的实时活动，显示几件在跑、几件在等你，还有等你回答的那句原话。小组件放在主屏上。在手机上就能看会话、回答问题、放行操作。',
		island: '灵动岛展开：等你回答的那句话，和已经等了多久',
		activity: '锁屏实时活动',
		widgets: '主屏小组件',
		cue: 'iPhone 上的 Cue 页'
	},
	agents: {
		title: '七家 Agent，用你自己的订阅',
		body: 'CuePad 能替你装好、登录这几家，之后照常用你已经付了钱的订阅。会话页看得到每一步和上下文用了多少；查得到额度的，还显示剩多少、几点重置。',
		git: 'CuePad 不管 git。要隔离工作区，照常用你的 worktree 工具，CuePad 可以和它一起用。'
	},
	native: {
		title: '原生 Swift，三端一套',
		points: [
			{ big: 'Swift', body: 'Mac、iPhone、iPad 是同一套原生代码，不是网页套壳。' },
			{ big: '0 账号', body: '不用注册。数据在你的设备和你自己的 iCloud 里。' },
			{ big: '开源', body: 'Apache 2.0。第三方库只有两个：Mac 自动更新用的 Sparkle，语音通话用的 WebRTC。' }
		]
	},
	faq: {
		title: '用之前你会想问的',
		items: [
			{
				q: '和 Orca、T3 Code、Claude 自己的桌面端有什么不同？',
				a: [
					'它们给你一个同时看很多 Agent 的工作台，带 worktree 隔离、逐行审改动、一键提 PR。CuePad 不管 git：手机上看得到 Agent 改了什么，隔离、提交、合并照常用你自己的工具。',
					'CuePad 的重心是 Cue：一个替你看着这些会话的经理，每个会话单独定放多少权。会话被打断它续上，出错它重试或换模型，额度用完它等重置再接着做，做完它查一遍证据再告诉你结果。你只回答该你定的事。',
					'另外两点：它是原生 Swift 写的，Mac、iPhone、iPad 是同一个应用，锁屏和灵动岛上看得到谁在等你；它不要账号，几台设备之间只经你自己的 iCloud。',
					'要在一屏里并排盯着十几个会话、逐行看改动，选它们；想少盯一点，试试 CuePad。两类可以一起用。'
				]
			},
			{
				q: '用 CuePad 会不会让我的订阅被封？',
				a: [
					'我们没法替各家服务商做保证。CuePad 做的事和你在终端里做的一样：启动你自己装好、自己登录的官方命令行（claude、codex、pi 这些），会话就在它们里面跑。',
					'CuePad 不读它们的登录文件，不绕过它们直接调模型接口，也不改它们发出去的请求。',
					'有一个例外：用 Codex 的声音和 Cue 通话时，CuePad 向 Codex 要来你 ChatGPT 账号的登录令牌，直接连 OpenAI 的实时语音。用系统语音，或者不通话，就不会发生。'
				]
			},
			{
				q: '我的数据去哪了？',
				a: [
					'在你的设备上，和你自己的 iCloud 私有库里。没有 CuePad 账号，我们也没有存你数据的服务器。笔记、对话、记忆这些正文在设备上加密后才进 iCloud。',
					`除了进你自己的 iCloud，平时离开设备的只有这些：门铃（一台设备有了改动，经我们的中转告诉你的其他设备"有新东西了"，不带内容，它们自己去 iCloud 拉）；锁屏和灵动岛要显示的内容（会话名、等你回答的那句话），由 Mac 经中转交给苹果推送服务，只转不存；用 Codex 的声音通话时你的声音，直接到 OpenAI（用系统语音时不出设备）；Mac 版每小时去 GitHub 查一次更新。中转的代码<a href="${relaySource}">在仓库里</a>，可以自己架一个。另外几样只在你用到时才发生：在 CuePad 里安装 Agent、显示内容里的网络图片、用 UU 远程打开 Mac、点"反馈问题"。`,
					'你的 Agent 照常把对话发给它们各自的模型服务商，这一段和你不用 CuePad 时一样。',
					`数据随时拿得走、删得净：设置 › 我的数据 ›"导出…"把全部内容写成普通文件夹（Markdown 和原附件）；"删除…"清掉这台设备和你 iCloud 里 CuePad 的全部记录。不想让手机遥控这台 Mac，在 Mac 的设置里关掉"允许手机遥控"，手机就只能看、不能让它做事。<a href="${yourData.zh}">怎么导出、删除和卸载</a>。`
				]
			},
			{
				q: '诊断上报会发什么？',
				a: [
					'CuePad 自己什么都不发给我们：没有统计、没有遥测，也没有第三方崩溃上报。',
					'出过崩溃或卡顿时，系统给的诊断报告（连同卡住前后那一分钟的日志、每天的用量统计）存在这台设备上；连着 iCloud 时，经你自己的 iCloud 送到你自己的 Mac，方便你让 Agent 去读。想发给我们排查，在报告里点"导出诊断"复制出要点，或在设置里点"反馈问题"，在浏览器里开一个预填了版本、机型、系统版本的 GitHub issue，发不发、发什么由你定。',
					'例外是苹果自己的渠道：用 TestFlight 测试版，或在系统里选了与开发者共享分析数据时，苹果会把崩溃报告和你提交的反馈转给开发者。'
				]
			}
		],
		privacy: '完整的隐私说明'
	},
	end: {
		title: '去睡吧，Cue 醒着。',
		sub: '装上 CuePad，对 Cue 说第一句话。'
	},
	footer: {
		license: 'Apache 2.0 开源',
		source: '源码',
		build: '从源码构建',
		releases: '更新记录',
		discussions: '讨论区',
		privacy: '隐私'
	}
};

export type Copy = typeof zh;

const en: Copy = {
	lang: 'en',
	htmlLang: 'en',
	home: '/',
	privacyPath: '/privacy',
	switchLabel: '中文',
	meta: {
		title: 'Say it once in CuePad. Cue sees it through',
		description:
			'A native notebook for coding agents on Mac, iPhone and iPad. Tell Cue what you want; it hands the work to the Claude Code, Codex or other agent you already use and keeps it moving until it’s done.'
	},
	nav: { github: 'GitHub', privacy: 'Privacy' },
	hero: {
		title: ['Stop babysitting your agents.', 'Say it once. Cue sees it through.'],
		sub: ['CuePad is a native notebook for coding agents on Mac, iPhone and iPad.', 'Cue hands the work to Claude Code, Codex or whichever agent you already use, and only comes back for the calls that are yours.'],
		mac: 'Download for Mac',
		iphone: 'Join the iPhone beta',
		requires: ['Requires macOS 26 on Apple silicon, or iOS 26.', 'Free, open source, no sign-up.'],
		shot: 'CuePad on the Mac: what needs you and your projects on the left, the task board in the middle, Cue’s panel on the right'
	},
	film: { play: 'Play the 30-second demo', label: 'Demo: telling Cue something on iPhone, Cue creating a task, handing it to an agent and reporting back with evidence, then the Dynamic Island and Lock Screen' },
	how: {
		title: 'You say it. Cue handles the rest.',
		steps: [
			{
				title: 'Say it',
				body: 'Type or say it in the Cue panel on your Mac, or on your phone. Cue turns it into a task and files it under the right project.',
				shot: 'The Cue panel: Cue reports a finished job, with the sessions it checked on while you were away'
			},
			{
				title: 'Cue hands it off',
				body: 'Cue opens a session with the agent you picked. It runs on your own Mac, on your own subscription.',
				shot: 'A session: the agent editing code and running tests, every step visible'
			},
			{
				title: 'Cue sees it through',
				body: 'Interrupted? It resumes. Errors? It retries or switches models. Out of quota? It moves to another agent, or waits for the reset and carries on. When it’s done, Cue checks the evidence and tells you in a sentence or two.',
				shot: 'The board: To do, Active, Needs you and Done'
			}
		]
	},
	tiers: {
		title: 'You decide how much to hand over',
		lead: 'Each session has its own level. Switch any time, or just tell Cue “you take it” or “your call”.',
		label: 'How much Cue handles',
		items: [
			{ name: 'Mine', gist: 'Left for you', body: 'Your session. Cue stays out of it and only speaks up when you ask it to pass something on or check progress.' },
			{
				name: 'Cue nudges',
				gist: 'Keeps it moving, makes no calls',
				body: 'Cue only does what needs no judgment: resumes what got interrupted, retries what failed, switches models, pings stuck subagents. Questions and proposals from the agent wait for you, untouched.'
			},
			{
				name: 'Cue decides',
				gist: 'Decides like you would, until done',
				body: 'Cue makes technical calls and trade-offs from your rules and what it remembers about you, then gets on with it. The reasoning goes into the session, so you can see why when you’re back.'
			}
		],
		alwaysTitle: 'At every level, these stay yours',
		always: 'Pushing and merging, releasing and deploying, deleting files or data, touching anything outside the project, going over budget, passwords and payments, and matters of taste: how it looks, the colors, the wording. They land in “Needs you”, one tap to answer.'
	},
	phone: {
		title: 'Know who’s waiting without opening the app',
		body: 'A Live Activity on the Lock Screen and in the Dynamic Island shows what’s running, what’s waiting, and the exact question waiting for you. Widgets sit on your Home Screen. Read sessions, answer questions and approve actions right from your phone.',
		island: 'The expanded Dynamic Island: the question waiting for you, and how long it’s been waiting',
		activity: 'Lock Screen Live Activity',
		widgets: 'Home Screen widgets',
		cue: 'Cue on iPhone'
	},
	agents: {
		title: 'Seven agents, your own subscriptions',
		body: 'CuePad can install and sign in to any of these for you, then runs them on the plans you already pay for. Every session shows each step and how much context is used, plus remaining quota and reset time where the provider reports them.',
		git: 'CuePad stays out of git. If you isolate work in worktrees, keep using your worktree tool; CuePad works alongside it.'
	},
	native: {
		title: 'Native Swift, one app on three devices',
		points: [
			{ big: 'Swift', body: 'Mac, iPhone and iPad run the same native code. No web wrapper.' },
			{ big: 'No account', body: 'Nothing to sign up for. Your data lives on your devices and in your own iCloud.' },
			{ big: 'Open source', body: 'Apache 2.0. Just two third-party libraries: Sparkle for Mac updates and WebRTC for voice calls.' }
		]
	},
	faq: {
		title: 'Before you try it',
		items: [
			{
				q: 'How is it different from Orca, T3 Code or Claude’s own desktop app?',
				a: [
					'They give you a workspace for watching many agents at once, with worktree isolation, diff review and one-click pull requests. CuePad doesn’t manage git: on your phone you can read what an agent changed, and for everything else you keep using the worktree tool you like.',
					'CuePad is built around Cue, a manager that watches those sessions for you, with a level of autonomy you set per session. It resumes a session that was interrupted, retries or switches model on errors, waits out a quota reset, checks the evidence when the work is done, and tells you the result. You answer only the calls that are yours.',
					'Two more things: it’s native Swift, one app across Mac, iPhone and iPad, with the Lock Screen and Dynamic Island showing who’s waiting on you; and there’s no account, so your devices sync only through your own iCloud.',
					'If you want a dozen sessions side by side and every diff in front of you, pick one of those. If you want to watch less, try CuePad. They work side by side.'
				]
			},
			{
				q: 'Will CuePad get my subscription banned?',
				a: [
					'We can’t speak for the providers. What CuePad does is what you’d do in a terminal: it launches the official CLIs you installed and signed in to yourself (claude, codex, pi and the rest), and your sessions run inside them.',
					'CuePad doesn’t read their login files, doesn’t call model APIs behind their backs, and doesn’t alter the requests they send.',
					'One exception: voice calls with Cue in a Codex voice ask Codex for your ChatGPT sign-in token and connect straight to OpenAI’s realtime voice. With the system voice, or if you never start a call, that never happens.'
				]
			},
			{
				q: 'Where does my data go?',
				a: [
					'It stays on your devices and in your own private iCloud database. There’s no CuePad account and no server of ours holding your data. Notes, chats and memories are encrypted on the device before they go to iCloud.',
					`Besides your own iCloud, this is all that normally leaves your devices: doorbells (when one device changes something, our relay tells your other devices “there’s something new”, with no content, and they fetch it from iCloud themselves); what the Lock Screen and Dynamic Island show (session names, the question waiting for you), which the Mac hands to Apple’s push service through the relay, passed on and never stored; your voice during calls in a Codex voice, which goes straight to OpenAI (with the system voice it never leaves the device); and an hourly update check against GitHub from the Mac app. The relay’s code is <a href="${relaySource}">in the repo</a> if you’d rather run your own. A few more things happen only when you use them: installing an agent from CuePad, showing a web image in your content, opening your Mac with UU Remote, and “Send feedback”.`,
					'Your agents still send your conversations to their own model providers, exactly as they would without CuePad.',
					`Your data is yours to take or erase at any time. Settings › My data › “Export…” writes everything to a plain folder (Markdown and the original attachments); “Delete…” wipes CuePad’s records from this device and your iCloud. To stop your phone from driving your Mac, turn off “Allow remote control” in the Mac’s settings; the phone can still look, but not act. <a href="${yourData.en}">How to export, delete and uninstall</a>.`
				]
			},
			{
				q: 'What does CuePad report back?',
				a: [
					'CuePad itself sends us nothing: no analytics, no telemetry, no third-party crash reporting.',
					'If the app crashes or hangs, the system’s diagnostic report (with the minute of log around a hang and daily usage stats) stays on that device and, when iCloud is on, travels through your own iCloud to your own Mac so your agents can read it. To send one to us, open the report and use “Export diagnostics” to copy the summary, or use “Send feedback” in Settings to open a GitHub issue in your browser prefilled with the app version, device model and OS version. Whether and what you send is up to you.',
					'The exception is Apple’s own channel: on TestFlight builds, or if you chose to share analytics with developers in system settings, Apple passes crash reports and feedback you submit on to the developer.'
				]
			}
		],
		privacy: 'Full privacy policy'
	},
	end: {
		title: 'Go to sleep. Cue’s up.',
		sub: 'Get CuePad and say your first sentence to Cue.'
	},
	footer: {
		license: 'Open source, Apache 2.0',
		source: 'Source',
		build: 'Build from source',
		releases: 'Releases',
		discussions: 'Discussions',
		privacy: 'Privacy'
	}
};

export const copy: Record<Lang, Copy> = { zh, en };

export const contacts = { securityAdvisory, issues, contributing };
