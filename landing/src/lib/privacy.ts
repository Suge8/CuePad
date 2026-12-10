import type { Lang } from './copy';
import { relaySource, issues, securityAdvisory } from './links';

type Section = { title: string; body: string[] };
export type Privacy = { title: string; updated: string; intro: string; sections: Section[]; back: string };

const updated = '2026-12-10';

export const privacy: Record<Lang, Privacy> = {
	zh: {
		title: '隐私说明',
		updated: `生效日期 ${updated}`,
		intro: 'CuePad 不收集你的个人数据。没有 CuePad 账号，没有统计、没有遥测，我们没有存放你内容的服务器。下面逐条写清楚哪些东西会离开你的设备、去哪、为什么。',
		sections: [
			{
				title: '你的内容存在哪',
				body: [
					'在每台设备本机的资料库里。打开 iCloud 同步后，同时存在你自己的 iCloud 私有数据库（CloudKit）里，由苹果替你保管，我们看不到。',
					'笔记、任务、对话、Cue 的记忆、项目名这些正文，在设备上加密后才上传 iCloud（CloudKit 的加密字段）；时间、状态这类元数据不加密。附件文件也存在你的 iCloud 里。'
				]
			},
			{
				title: '经过我们中转的',
				body: [
					`中转是作者运行的一台小服务器（relay.cue-pad.com），代码<a href="${relaySource}">在仓库里</a>，你也可以自己架一个。它不落盘、不记录内容。它能看到设备的 IP 地址、一个由你 iCloud 里的密钥算出的房间号（用来把你自己的几台设备连在一起）、以及它们什么时候连接。经过它的只有三样：`,
					'门铃：一台设备有了改动，告诉你的其他设备"iCloud 里有新东西了"。不带内容，它们自己去 iCloud 拉。',
					'锁屏与灵动岛：Mac 把实时活动要显示的内容（会话名、等你回答的那句话）交给中转，由它转给苹果推送服务（APNs）。这些内容以明文经过中转，只转不存；请求必须用你的房间密钥签名。',
					'语音通话的信令：用你 iCloud 里的密钥在你的设备之间端到端加密，中转读不到。'
				]
			},
			{
				title: '其他第三方',
				body: [
					'苹果：iCloud 同步与推送通知，按苹果的隐私政策处理。',
					'OpenAI：只在你和 Cue 语音通话时。你的声音从设备直接发到 OpenAI 的实时语音服务，使用你自己的 ChatGPT 账号（CuePad 向你本机的 Codex 要来登录令牌），不经过我们的中转。',
					'GitHub：Mac 版每小时向 GitHub 查一次更新，并从那里下载安装包。GitHub 会看到你的 IP 地址。',
					'网易 UU 远程：只在你从 iPhone 选择远程控制 Mac 时，CuePad 打开 UU 远程 App，之后的连接由它处理，按它的隐私政策。',
					'你的 Agent：Claude Code、Codex 等由你自己安装、自己登录，CuePad 只是启动它们。它们把对话发给各自的模型服务商，按各自的条款与隐私政策。'
				]
			},
			{
				title: '诊断',
				body: [
					'CuePad 不向我们发送任何诊断。',
					'出过崩溃或卡顿时，苹果系统给的诊断报告（MetricKit）存在那台设备上；连着 iCloud 时，经你自己的 iCloud 私有库送到你自己的 Mac。在 iPhone 上点"把最近日志发到 Mac"，会把 CuePad 最近 15 分钟的日志同样经你的 iCloud 送到你的 Mac（~/Library/Logs/CuePad），系统已为标成私密的内容打码。',
					'要发给我们排查，在诊断报告里点"导出诊断"复制出要点，由你决定发不发、发给谁。'
				]
			},
			{
				title: '本地网络',
				body: [
					'在手机上看 Mac 上跑着的网页（活预览）时，Mac 在你的局域网里开一个端口，连接用预共享密钥加密（TLS）。只在你打开活预览时开着。'
				]
			},
			{
				title: '删除',
				body: [
					'删掉 App 就删掉了本机的资料库。iCloud 里的数据可以在系统设置里删除：在 iPhone 上打开"设置"→ 你的名字 →"iCloud"→"管理账户储存空间"，找到 CuePad。'
				]
			},
			{
				title: '儿童',
				body: ['CuePad 不面向儿童，也不收集任何人的个人数据。']
			},
			{
				title: '变更与联系',
				body: [
					`这份说明改动时会更新上面的日期，改动记录在 GitHub 仓库的历史里。有问题请<a href="${issues}">开一个 issue</a>；安全问题请走<a href="${securityAdvisory}">私密报告</a>。`
				]
			}
		],
		back: '回到首页'
	},
	en: {
		title: 'Privacy Policy',
		updated: `Effective ${updated}`,
		intro: 'CuePad doesn’t collect your personal data. There’s no CuePad account, no analytics, no telemetry, and no server of ours holding your content. Below is exactly what leaves your devices, where it goes, and why.',
		sections: [
			{
				title: 'Where your content lives',
				body: [
					'In a local database on each device. With iCloud sync on, it also lives in your own private iCloud database (CloudKit), kept by Apple on your behalf. We can’t see it.',
					'The text of your notes, tasks, chats, Cue’s memories and project names is encrypted on the device before it goes to iCloud (CloudKit encrypted fields). Metadata such as timestamps and status is not. Attached files are stored in your iCloud too.'
				]
			},
			{
				title: 'What passes through our relay',
				body: [
					`The relay is a small server run by the author (relay.cue-pad.com). Its code is <a href="${relaySource}">in the repo</a>, and you can run your own. It keeps nothing on disk and logs no content. It sees device IP addresses, a room ID derived from a key in your iCloud (which links your own devices to each other), and when they connect. Only three things pass through it:`,
					'Doorbells: when one device changes something, your other devices hear “there’s something new in iCloud”. No content; they fetch the change from iCloud themselves.',
					'Lock Screen and Dynamic Island: the Mac hands what the Live Activity shows (session names, the question waiting for you) to the relay, which passes it to Apple Push Notification service (APNs). This content passes through in plain form and is never stored; every request must be signed with your room key.',
					'Voice call signaling: end-to-end encrypted between your devices with a key from your iCloud. The relay can’t read it.'
				]
			},
			{
				title: 'Other third parties',
				body: [
					'Apple: iCloud sync and push notifications, under Apple’s privacy policy.',
					'OpenAI: only during voice calls with Cue. Your voice goes straight from your device to OpenAI’s realtime voice service under your own ChatGPT account (CuePad asks the Codex on your Mac for its sign-in token). It doesn’t pass through our relay.',
					'GitHub: the Mac app checks GitHub for updates every hour and downloads them from there. GitHub sees your IP address.',
					'NetEase UU Remote: only if you choose to control your Mac from your iPhone. CuePad opens the UU Remote app, which handles the connection under its own privacy policy.',
					'Your agents: you install and sign in to Claude Code, Codex and the rest yourself; CuePad only launches them. They send your conversations to their own model providers under their own terms and privacy policies.'
				]
			},
			{
				title: 'Diagnostics',
				body: [
					'CuePad sends no diagnostics to us.',
					'If the app crashes or hangs, the system’s diagnostic report (MetricKit) stays on that device and, with iCloud on, travels through your own private iCloud database to your own Mac. On iPhone, “Send recent logs to Mac” sends CuePad’s last 15 minutes of logs the same way, to ~/Library/Logs/CuePad on your Mac, with anything marked private redacted by the system.',
					'To send a report to us, open it and use “Export diagnostics” to copy the summary. Whether and where you send it is up to you.'
				]
			},
			{
				title: 'Local network',
				body: [
					'While you view a web page running on your Mac from your phone (live preview), the Mac opens a port on your local network, encrypted with a pre-shared key (TLS). It’s only open while live preview is.'
				]
			},
			{
				title: 'Deleting your data',
				body: [
					'Deleting the app deletes its local database. To remove the iCloud copy, on iPhone open Settings → your name → iCloud → Manage Account Storage and find CuePad.'
				]
			},
			{
				title: 'Children',
				body: ['CuePad isn’t directed at children and collects no one’s personal data.']
			},
			{
				title: 'Changes and contact',
				body: [
					`When this policy changes, the date above changes and the edit shows up in the GitHub history. Questions: <a href="${issues}">open an issue</a>. Security issues: <a href="${securityAdvisory}">report privately</a>.`
				]
			}
		],
		back: 'Back to home'
	}
};
