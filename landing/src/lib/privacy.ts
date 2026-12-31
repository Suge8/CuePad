import type { Lang } from './copy';
import { relaySource, issues, securityAdvisory, yourData } from './links';

// 每一条的出处在 docs/privacy-facts.md（带代码位置）；那份改了，这里跟着改。
type Section = { title: string; body: string[] };
export type Privacy = { title: string; updated: string; intro: string; sections: Section[]; back: string };

const updated = '2026-12-31';
const facts = 'https://github.com/Suge8/CuePad/blob/main/docs/privacy-facts.md';

export const privacy: Record<Lang, Privacy> = {
	zh: {
		title: '隐私说明',
		updated: `生效日期 ${updated}`,
		intro: 'CuePad 没有账号，不带统计、广告或崩溃上报 SDK，不追踪你。开发者收不到你的任何内容。下面逐条写清楚哪些东西存在哪、会离开你的设备去哪、为什么。',
		sections: [
			{
				title: '存在你设备上的',
				body: [
					'你的资料库（项目、灵感、任务、会话和对话记录、Cue 的记忆、设置）、附件、偏好设置，以及崩溃和卡顿的诊断（连同卡住前后那一分钟的日志、每天的用量统计）。',
					'只在 Mac 上：你在设置里打开了才有的 cuepad 命令（~/.local/bin 里的链接）和登录项；没有文件夹的项目开工时在 ~/CuePad 下建的项目文件夹。CuePad 不往各家 Agent 的配置目录装钩子，也不自己往里写；唯一会写的是你点"一键整理"技能与规则时（在"技能与规则"页或首次设置里）：把 ~/.agents/skills 里的共享技能链进读不到它的那几家的技能目录，把全局规则并进 ~/.config/agents/AGENTS.md 并让各家的规则文件链到它，被并掉的原文件进废纸篓。'
				]
			},
			{
				title: '存在你自己 iCloud 里的',
				body: [
					'打开同步后，资料库同步进你自己的 iCloud 私有数据库（CloudKit），只有你能读，开发者在后台也看不到。正文类字段（文字、对话记录、账号名、额度详情、技能）用 CloudKit 加密字段存；标识、时间、状态这类不加密。',
					'你在手机或 iPad 上打开过的项目文件夹：头一回打开它之后，那台 Mac 才放一份进来，并让它跟着更新（文件名、不大的文字文件连同最近改掉的几行、最近图片的小图；别的文件，点开哪份送哪份）。同一个仓库另开的工作目录（git worktree）里，还没合并的改动也算在内。git 忽略的文件和私钥不送；没打开过的文件夹，里面的东西不离开 Mac。',
					'另外两样也在这里：几台设备在中转上互相认出的那把密钥；iPhone 和 iPad 送给你自己 Mac 的诊断。'
				]
			},
			{
				title: '经过我们中转的',
				body: [
					`开发者运行一台中转服务器 relay.cue-pad.com，代码<a href="${relaySource}">在仓库里</a>，可以自己架一个。它不写盘，只记一行启动日志；内容只在转发的那一刻待在内存里。它能看到你设备的 IP 地址、一个由你 iCloud 里的密钥算出的房间号（把你自己的几台设备连在一起）、连接时间，以及转发时的实时活动内容。经过它的只有三样：`,
					'门铃：告诉你的其他设备"iCloud 里有新改动了"，不带内容。',
					'锁屏与灵动岛：Mac 把实时活动要显示的内容（会话名、等你回答的那句话）经中转交给苹果推送服务（APNs）。这些内容不加密地经过中转；请求必须用你的房间密钥签名。',
					'语音通话的信令：用你 iCloud 里的密钥在你的设备之间端到端加密，中转读不到。用系统语音从 iPhone 或 iPad 通话时，你说的话和 Cue 的回答也变成文字走这里。'
				]
			},
			{
				title: '只在你用到某个功能时',
				body: [
					'用 Codex 的声音和 Cue 通话：你的声音和通话文字记录直接从你说话的那台设备（Mac、iPhone 或 iPad）发到 OpenAI，用你自己的 ChatGPT/Codex 登录。通话由 Mac 用你的 Codex 登录建立，iPhone 或 iPad 经中转的加密信令找到 Mac。',
					'用系统语音和 Cue 通话：听写和朗读都在你说话的那台设备上，声音不出设备。第一次用时向苹果下载听写的语言包。',
					'你开的会话：你选的 Agent（Claude Code、Codex、Pi、OpenCode、Grok Build、DeepSeek Harness、Antigravity）用你自己的登录或 API 密钥，收到你的提示、附件和它在项目里读的文件。',
					'在 CuePad 里安装 Agent：向该 Agent 官方安装脚本所在的网站发一次下载请求。',
					'Mac 版更新：每小时向 GitHub 查一次更新，从那里下载。GitHub 能看到你的 IP 地址和请求里的版本号。',
					'内容里的 Markdown 图片链接被显示时：向链接里的网站发一次下载请求。',
					'从手机用 UU 远程打开 Mac：交给网易 UU 远程 App，按它自己的隐私政策处理。',
					'"反馈问题"：在浏览器里打开一个 GitHub issue，预填 CuePad 版本、机型和系统版本，提交什么由你定。',
					'TestFlight 测试版，或你在系统里选了与开发者共享时的 App Store 版：苹果会把崩溃报告和你提交的反馈在 App Store Connect 里给开发者看。'
				]
			},
			{
				title: '本地网络',
				body: ['在手机上看 Mac 上的开发服务器或窗口（预览）只走你的局域网，用来自你 iCloud 的预共享密钥做 TLS 加密。']
			},
			{
				title: '导出、删除与卸载',
				body: [
					`设置 › 我的数据 ›"导出…"把全部内容写成普通文件夹（每个项目一个文件夹，任务与灵感是 Markdown，附件是原文件）；"删除…"删掉这台设备上的资料库、附件与日志，同步开着时连你 iCloud 里 CuePad 的全部记录一起删，只留下几台设备互相认出的那把密钥（一串随机数，不含你的内容）。在 Mac 上卸载用设置 › 这台 Mac ›"移除 CuePad 装的东西"，它移除 cuepad 命令和登录项；技能与规则的整理结果是你的文件，留着，手动撤掉的办法见<a href="${yourData.zh}">你的数据</a>。`,
					'不想让手机遥控 Mac，在 Mac 的设置里关掉"允许手机遥控"：之后手机和 iPad 只能看，不能让这台 Mac 做事。'
				]
			},
			{
				title: '儿童',
				body: ['CuePad 不面向儿童，也不收集任何人的个人数据。']
			},
			{
				title: '变更与联系',
				body: [
					`每条事实和它对应的代码位置见<a href="${facts}">privacy-facts.md</a>。这份说明改动时会更新上面的日期，改动记录在 GitHub 历史里。有问题请<a href="${issues}">开一个 issue</a>；安全问题请走<a href="${securityAdvisory}">私密报告</a>。`
				]
			}
		],
		back: '回到首页'
	},
	en: {
		title: 'Privacy Policy',
		updated: `Effective ${updated}`,
		intro: 'CuePad has no account, no analytics, advertising or crash-reporting SDKs, and no tracking. The developer receives none of your content. Below is what is stored where, what leaves your devices, where it goes, and why.',
		sections: [
			{
				title: 'On your devices',
				body: [
					'Your library (projects, ideas, tasks, sessions and their transcripts, Cue’s memory, settings), attachments, preferences, and diagnostics for crashes and hangs (with the minute of log around a hang and daily usage stats).',
					'Mac only: the cuepad command (a link in ~/.local/bin) and the login item, only if you turn them on in Settings; and a project folder under ~/CuePad for each project that has none, made when it starts work. CuePad installs no hooks and doesn’t write into your agents’ config folders on its own. The one exception is when you choose “Tidy up” for skills and rules (on the Skills & rules page or in first-run setup): your shared skills in ~/.agents/skills get linked into the skills folders of agents that don’t read it, your global rules are merged into ~/.config/agents/AGENTS.md with each agent’s rules file linked to it, and the merged originals go to the Trash.'
				]
			},
			{
				title: 'In your own iCloud',
				body: [
					'With sync on, your library syncs to your private iCloud database (CloudKit). Only you can read it; the developer can’t see it, not even in Apple’s developer tools. Content fields (text, transcripts, account names, quota details, skills) are stored as CloudKit encrypted values; identifiers, timestamps and statuses are not.',
					'Project folders you open on your iPhone or iPad: only after you first open one does the Mac put a copy here and keep it current (file names, smaller text files with the lines last changed in them, previews of recent pictures; other files go up one at a time, when you open them). That includes unmerged changes in the same repository’s other working folders (git worktrees). Files git ignores and private keys stay on the Mac, and so does everything in folders you never open.',
					'Two more things live there: the key your devices use to find each other on the relay, and diagnostics your iPhone and iPad send to your own Mac.'
				]
			},
			{
				title: 'What passes through our relay',
				body: [
					`The developer runs one server, the relay at relay.cue-pad.com. Its code is <a href="${relaySource}">in the repo</a>, and you can run your own. It writes nothing to disk and logs only its startup line; content exists in memory only while it’s being forwarded. It sees your devices’ IP addresses, a room ID derived from a key in your iCloud (linking your own devices to each other), connection times, and Live Activity content while forwarding it. Only three things pass through it:`,
					'Doorbells: telling your other devices “there are new changes in iCloud”. No content.',
					'Lock Screen and Dynamic Island: the Mac sends what the Live Activity shows (session names, the question waiting for you) through the relay to Apple Push Notification service (APNs). This content passes through unencrypted; every request must be signed with your room key.',
					'Voice call signaling: end-to-end encrypted between your devices with a key from your iCloud. The relay can’t read it. With the system voice, a call from an iPhone or iPad also carries what you said and what Cue answers this way, as text.'
				]
			},
			{
				title: 'Only when you use a feature',
				body: [
					'Voice calls with Cue in a Codex voice: your voice and the call transcript go straight from the device you’re talking on (Mac, iPhone or iPad) to OpenAI, under your own ChatGPT/Codex login. The Mac sets up the call with your Codex login; an iPhone or iPad reaches the Mac for that through the relay’s encrypted signaling.',
					'Voice calls with Cue in the system voice: dictation and speech run on the device you’re talking on, and the audio never leaves it. The first call downloads a dictation language pack from Apple.',
					'Sessions you start: the agent you chose (Claude Code, Codex, Pi, OpenCode, Grok Build, DeepSeek Harness, Antigravity), under your own login or API key, receives your prompts, attachments and the files it reads in your project.',
					'Installing an agent from CuePad: one download request to that agent’s official install script host.',
					'Mac updates: an hourly check against GitHub, and downloads from there. GitHub sees your IP address and the app version in the request.',
					'Showing a Markdown image link in your content: one download request to the host in that link.',
					'Opening your Mac from the phone with UU Remote: handed to the NetEase UU Remote app, under its own privacy policy.',
					'“Send feedback”: opens a GitHub issue in your browser, prefilled with the CuePad version, device model and OS version. You choose what to submit.',
					'TestFlight builds, and App Store builds if you opted in to share with developers: Apple shows crash reports and feedback you send to the developer in App Store Connect.'
				]
			},
			{
				title: 'Local network',
				body: ['Seeing a Mac dev server or window on your phone (live preview) stays on your local network, over TLS with a pre-shared key from your iCloud.']
			},
			{
				title: 'Export, delete and uninstall',
				body: [
					`Settings › My data › “Export…” writes everything to a plain folder (a folder per project, tasks and ideas as Markdown, attachments as the original files). “Delete…” removes the library, attachments and logs on this device and, while sync is on, every CuePad record in your iCloud, except the key your devices use to find each other (a random number with none of your content in it). To uninstall on the Mac, use Settings › This Mac › “Remove what CuePad installed”, which removes the cuepad command and the login item. A skills-and-rules tidy is your files and stays; how to undo it by hand is in <a href="${yourData.en}">Your data</a>.`,
					'To stop your phone from driving your Mac, turn off “Allow remote control” in the Mac’s settings. Your iPhone and iPad can then look, but not make that Mac do anything.'
				]
			},
			{
				title: 'Children',
				body: ['CuePad isn’t directed at children and collects no one’s personal data.']
			},
			{
				title: 'Changes and contact',
				body: [
					`Every fact here, with the code behind it, is in <a href="${facts}">privacy-facts.md</a>. When this policy changes, the date above changes and the edit shows up in the GitHub history. Questions: <a href="${issues}">open an issue</a>. Security issues: <a href="${securityAdvisory}">report privately</a>.`
				]
			}
		],
		back: 'Back to home'
	}
};
