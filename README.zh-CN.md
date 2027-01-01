<p align="right"><a href="README.md">English</a> | 简体中文</p>

<p align="center">
  <img src="design/readme/hero-zh.webp" alt="CuePad 的 Mac 主窗口从像素云海里升起，线条小人 Cue 站在窗口上沿" width="880" />
</p>

<h1 align="center">CuePad</h1>

<p align="center">
  <b>别再盯着 Agent。说一句，Cue 替你盯到做完。</b><br />
  Mac、iPhone、iPad 上的原生 Agent 笔记本。
</p>

<p align="center">
  <a href="https://github.com/Suge8/CuePad/releases/latest/download/CuePad-mac.zip"><b>下载 Mac 版</b></a> ·
  <a href="https://testflight.apple.com/join/JWSNdWyE"><b>加入 iPhone 公测</b></a>（TestFlight）·
  <a href="https://cue-pad.com/zh">cue-pad.com</a>
</p>

## 它做什么

<p align="center">
  <a href="https://cue-pad.com/video/cuepad-demo-zh.mp4"><img src="design/readme/film-zh.webp" alt="循环演示：在 iPhone 上对 Cue 说一句，Cue 派给 Agent，盯到做完" width="720" /></a><br />
  <a href="https://cue-pad.com/video/cuepad-demo-zh.mp4">▶ 看 30 秒演示</a>
</p>

你在 Mac 右边的 Cue 栏里，或者在手机上，对 Cue 说一句要做什么。然后 Cue：

- **派活**：把这句话变成任务，开一个会话交给你选的那家 Agent（Claude Code、Codex、Pi 等七家）。会话跑在你自己的 Mac 上，用你自己的订阅。
- **盯着**：被打断就续上，出错就重试或换模型，额度用完就换一家，或者等重置了接着做。
- **收尾**：做完了查一遍证据，用一两句话告诉你结果。

放多少权由你定，每个会话单独一档：**自己来**（Cue 不碰）、**Cue 推进**（只做不用拿主意的事）、**Cue 全权**（照你的规矩和习惯替你判断）。推送、发布、删数据、花钱和审美取舍，哪一档都留给你，在"等你"那一栏点一下就能回答。

<p align="center">
  <img src="design/readme/phone-zh.webp" alt="iPhone 上的 Cue 页，顶上是展开的灵动岛，两边是锁屏实时活动和主屏小组件" width="640" />
</p>

不开 App 也知道谁在等你：灵动岛和锁屏上的实时活动显示几件在跑、几件在等你，还有等你回答的那句原话；主屏有小组件。

## 安装

| | 怎么装 | 系统要求 |
| --- | --- | --- |
| Mac | 下载 [CuePad-mac.zip](https://github.com/Suge8/CuePad/releases/latest/download/CuePad-mac.zip)，解压后拖进"应用程序"；或者 `brew install --cask suge8/tap/cuepad`。之后都自动更新。 | macOS 26、Apple 芯片 |
| iPhone、iPad | [加入 TestFlight 公开测试](https://testflight.apple.com/join/JWSNdWyE) | iOS 26、iPadOS 26 |

不用注册账号。几台设备之间经你自己的 iCloud 同步。

数据随时拿得走、删得净：全部导出成普通的 Markdown 文件，一步删掉设备上和你 iCloud 里的全部数据，在 Mac 上干净卸载。见[你的数据](docs/your-data.zh-CN.md)。

## 第一次用

1. 在 Mac 上打开 CuePad，选一家给 Cue 用的 Agent。还没装的，CuePad 可以替你装好、登录。
2. 对 Cue 说一句，比如"把首页的 RSS 改成全文输出，改完跑一遍测试，没问题就发我看看"。
3. 在登着同一个 iCloud 账号的 iPhone 上打开 CuePad，在手机上看着它做完。

[上手文档](docs/quickstart.zh-CN.md)里有三档放权、怎么和你自己的 worktree 工具搭着用、`cuepad` 命令，以及出问题时先查什么。

## 和别家比

| | CuePad | Orca、T3 Code 这一类 |
| --- | --- | --- |
| 重心 | 一个经理 Agent 替你看着会话，只带回该你定的事 | 一个并排看很多会话的工作台 |
| Git | 不管。配你顺手的 worktree 工具一起用 | worktree 隔离、看改动、提 PR |
| 客户端 | 原生 Swift，Mac、iPhone、iPad | 多为 Electron，也有 Windows 和 Linux |
| 平台 | 只有 Apple 平台，macOS 26、iOS 26 起 | Mac、Windows、Linux、iOS、Android |

要在一屏里并排盯着十几个会话、逐行看改动，选它们；想少盯一点，试试 CuePad。两类可以一起用。

## 用之前你会想问的

**会不会让我的订阅被封？** 我们没法替各家服务商做保证。CuePad 做的事和你在终端里一样：启动你自己装好、自己登录的官方命令行（claude、codex、pi 这些），会话就在它们里面跑。它不读它们的登录文件，不绕过它们直接调模型接口，也不改它们发出去的请求。例外是用 Codex 的声音和 Cue 通话：CuePad 向 Codex 要来你 ChatGPT 账号的登录令牌，直接连 OpenAI 的实时语音；用系统语音，或者不通话，就不会发生。

**数据去哪？** 在你的设备和你自己的 iCloud 私有库里。笔记、对话、记忆这些正文在设备上加密后才进 iCloud。除了进 iCloud，平时离开设备的只有：经我们中转的"门铃"（只说"有新东西了"，不带内容）、锁屏和灵动岛要显示的内容（经中转交给苹果推送服务，只转不存）、用 Codex 的声音通话时你的声音（直接到 OpenAI；用系统语音时不出设备）、Mac 版每小时一次的更新检查（GitHub）。安装 Agent、显示内容里的网络图片、UU 远程、"反馈问题"只在你用到时才发。中转的代码在 [`relay/`](relay)，可以自己架一个。设置 › 我的数据 里能全部导出、全部删除；在 Mac 上关掉"允许手机遥控"，手机就只能看、不能让它做事。

**诊断上报发什么？** CuePad 自己什么都不发给我们：没有统计、没有遥测，也没有第三方崩溃上报。崩溃和卡顿报告存在本机，连着 iCloud 时经你自己的 iCloud 送到你自己的 Mac。要发给我们，由你在报告里点"导出诊断"复制出来。例外是苹果的渠道：用 TestFlight 测试版，或你选了与开发者共享分析数据时，苹果会把崩溃报告转给开发者。

完整的说明见[隐私说明](https://cue-pad.com/zh/privacy)，每条事实和对应的代码见 [privacy-facts](docs/privacy-facts.md)。

## 支持的 Agent

Pi、Claude Code、Codex、OpenCode、Grok Build、DeepSeek Harness、Antigravity。

CuePad 不管 git。要隔离工作区，照常用你的 worktree 工具，CuePad 可以和它一起用。

## 从源码构建

见 [CONTRIBUTING](.github/CONTRIBUTING.md)。

## 许可

[Apache 2.0](LICENSE)。第三方组件的许可见 [THIRD-PARTY-NOTICES](THIRD-PARTY-NOTICES.md)。
