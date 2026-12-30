# 快速上手

<p align="right"><a href="quickstart.md">English</a> | 简体中文</p>

写给已经在终端里用 Claude Code、Codex 或 Pi 的开发者。从下载到交出第一件任务，再讲 CuePad 怎么和你现有的做法搭着用。

## 三分钟跑起来

**安装。** 下载 [CuePad-mac.zip](https://github.com/Suge8/CuePad/releases/latest/download/CuePad-mac.zip)，解压后把 CuePad 拖进"应用程序"；或者运行 `brew install --cask suge8/tap/cuepad`。需要 macOS 26，之后自动更新。不用注册账号。

**第一次打开。** 弹出「启用 Cue」面板，列出 CuePad 在这台 Mac 上找到的 Agent（Pi、Claude Code、Codex、OpenCode、Grok Build、DeepSeek Harness、Antigravity）。CuePad 不带模型：Cue 和你的任务都借一家你已登录的 Agent 来做，用你自己的订阅。

- 装好且已登录的：这一行有开关，默认开着。
- 装了没登录的：点「登录」，在浏览器里登录。Pi 这一行是「打开终端」，到 Pi 里输入 `/login`。
- 没装的：点「安装」（已有别家装好但还没登录时，先展开「装别的 Agent」；已有一家能用时，在 设置 › Agent 里装）。它运行这家 Agent 的官方安装脚本。Agent 需要 Node.js 时，这一行写明版本，「去官网」打开 nodejs.org。

点「接入并启用」。它接入开关开着的 Agent，CuePad 就能列出这台 Mac 上的会话；并在这台 Mac 上启用 Cue（「在这台 Mac 上启用」）。「以后再说」关掉面板。同样的开关在 设置 › Agent 里。

**对 Cue 说第一句。** 窗口右边的 Cue 栏写着「说一件想做的事，我来开工；要你拿主意时，我再找你。」在「对 Cue 说」里输入，或在任何地方按 ⌥Space（设置 › 快捷键 里可以换）。比如：

> 把首页的 RSS 改成全文输出，改完跑一遍测试，没问题就发我看看。

Cue 把它变成任务，在项目的文件夹里开一个会话交给 Agent，盯着它往前走，做完查一遍证据，用一两句话告诉你结果。看板有四列：待办、进行中、等你、已完成。如果你跳过了 Cue，Cue 栏里没有输入框，点里面的「在这台 Mac 上启用」就能打开；按 ⌥Space 仍能记灵感。

**在 iPhone 上看。** 加入 [TestFlight 公测](https://testflight.apple.com/join/JWSNdWyE)（iOS 26）。登录和 Mac 同一个 iCloud 账号，并在「设置 › 你的名字 › iCloud › 使用 iCloud 的 App」里打开 CuePad，之后自动同步。底栏是 Cue、进展、项目三格。在手机上也能对 Cue 说话。活还是 Mac 在做，所以 Mac 上要开着 CuePad：Cue 只在 CuePad 开着时工作。

## 三档放权

档位按会话各设一档。你自己开的会话从「自己来」起步；Cue 为任务开的会话从「Cue 全权」起步。

**自己来。** Cue 不碰。会话停下时不叫醒 Cue，也不给会话发话；只有你让 Cue 转话、问进展时，它才对这个会话说话。会话停下后，等你处理。

**Cue 推进。**「不做判断，帮你推进」。被打断，Cue 让它接着做；出错，重试或换模型；额度用完，换一家，或等重置后接着做；子代理久没动静，提醒它。Agent 说做完了，Cue 按任务正文或你交代的标准查证据，缺哪条让它补。Cue 不拿主意：Agent 问你的话、交回的方案与讲解、证据齐了的结果，都留在「等你」。会话等你回答时，直接留给你。

**Cue 全权。**「按你的习惯判断，直到做完」。Cue 替你拿主意：技术方案、取舍、放哪个项目、算不算做完、会话问的常规问题。它照你的规矩和它记得的事来定；没有规矩就按业内通行做法，两条路都行时选容易改回的。依据写在它对会话说的话里，你回来看得到。

**哪一档都留给你的。** 推送到远端、合并到共享分支、发布或部署、删除文件分支或数据、动项目以外的东西、超出预算，以及你的规矩里写明要先问你的事。还有你本人的密码、验证码和付款。审美取舍（界面长相、配色、文案语气）也是：Cue 让会话出几个方案的效果图，选哪个留给你。这些都在「等你」里等着，点一下就能回答。

**在哪里切换。**

- Mac：会话页顶上那条胶囊末端的 Cue 小图标。「自己来」时是灰的，其余档显示档位的名字。
- iPhone：点会话标题，选「交给 Cue」。
- 或者直接对 Cue 说，比如「我自己来」「你看着办」「交给你」。

## 和你现有的做法搭着用

**CuePad 不管 git。** 不建 worktree、不提 PR，也从不改动仓库。它只问 git 两件事，都是为了你在手机上打开的项目文件夹：哪些文件不用送，别的 worktree 里改了什么还没合并。会话页头会显示工作目录在哪个分支，是 worktree 的跟着写明，只读不改。要隔离工作区，照常用你的 worktree 工具。

**一个项目绑到一个文件夹。** 在侧栏里右键项目 ›「编辑项目…」› 文件夹。在这个文件夹里运行的 Agent 会话归到这个项目，新会话也开在这里。子文件夹也算；几个文件夹都匹配时，取最深的那个。项目文件夹里的 worktree 属于这个项目；放在它外面的是另一个文件夹，不匹配。

没绑文件夹的项目，第一次开工时建 `~/CuePad/<项目名>`（默认项目是 `~/CuePad/Default`）。这个文件夹是你的文件，CuePad 从不删它。每台 Mac 各绑各的。手机上只能从 Mac 上跑过 Agent 的文件夹里选；别的文件夹要在 Mac 上绑定。会话的菜单里可以用编辑器打开它的文件夹，或复制路径。

**你在终端里开的会话。** 接入之后，这台 Mac 上的会话都出现在 CuePad 里，终端里开的也在。CuePad 不装钩子，也不往你的 Agent 配置目录里写东西。这些会话是「自己来」，Cue 不碰。你在 CuePad 里对其中一个发话，CuePad 在后台接着它；它还开在终端里时，会提示「这个会话正开在别处（如终端里），先在那里退出再从 CuePad 接着说」。反过来要回终端，用会话菜单里的「在终端里接着」：会话在跑时点不了，CuePad 托管着的会先休眠。OpenCode 和 DeepSeek Harness 只显示 CuePad 自己开过的会话。要断开某家 Agent，在 设置 › Agent 里点它的圆钮。

## `cuepad` 命令

设置 › Agent ›「cuepad 命令」会建一个 `~/.local/bin/cuepad` 链接，指向 App 里的命令行工具，不需要管理员权限。`~/.local/bin` 不在 PATH 里时这一行会说；「复制命令」复制 `export PATH="$HOME/.local/bin:$PATH"`，加进你的 shell 配置。设置 › 这台 Mac ›「移除 CuePad 装的东西」把链接拿掉。CuePad 开的会话，指引里已经带着它的完整路径。用之前先打开一次 App：命令读写的是 App 的资料库。

在某个项目的文件夹里，命令只看这个项目。`--project <名称>` 换一个，`--all-projects` 去掉限制。给脚本用时加 `--json`。`cuepad --help` 列出全部。

```sh
# 记一条灵感（管道传入，或用 --body）
printf '试试流式输出 RSS' | cuepad card add

# 加一个任务
cuepad task add 写发布说明

# 搜灵感和任务（每个词都要匹配）
cuepad search deploy script

# 把本地开发服务开在会话旁边：由 Agent 运行
cuepad live 5173
```

`live` 是给 Agent 运行的：在 Mac 上的 CuePad 里、会话旁边打开你本地的开发服务，Agent 也能自己看、点这个页面。iPhone、iPad 和 Mac 在同一个网络时看得到。`cuepad live sim` 开 iOS 模拟器，`cuepad live app` 开你在做的 Mac 应用。它读 Agent 放进每条命令环境里的会话 id；在普通 shell 里会以 "not in an agent session" 停下。CuePad 开的会话已经知道它；在你自己的会话里，先让 Agent 运行 `cuepad live --help`。

## 作品

Agent 做的图、录屏、网页和文稿，就显示在回答里说到它的地方，手机和 Mac 上都能看、点得开。会话页右上角打开「作品」，是这个会话做过的全部。

写法是 `![名字](文件路径)`。CuePad 开的会话已经知道；在你自己的会话里，跟 Agent 说一声就行。支持网页、Markdown、图片、视频、音频、PDF、文稿、表格、演示文稿、3D 模型、diff 和文本。Mac 在答完时存下一份，经 iCloud 送到手机，所以 Mac 上要开着 CuePad。

## 出问题时

**Agent 没被认出来。** 设置 › Agent 里每家一个圆钮，带点的是还差一步。点圆钮看原因，比如「没有检测到」「… 太旧，需要 … 或更新」「找到了，但问版本没有回应，稍后再看」。CuePad 会查你的 PATH、登录 shell 的 PATH（所以 `.zshrc` 里的 export 算数）、`~/.local/bin`、`~/.bun/bin`、`~/.npm-global/bin`、`/opt/homebrew/bin`、`/usr/local/bin`，以及各家自己的安装目录。装在别处的，把它加进 PATH。然后切回 CuePad：接入面板会重新检查，设置页重新打开时也会。

**手机上没同步过来。** 按顺序查。

1. 两台设备登的是同一个 iCloud 账号，并且在「使用 iCloud 的 App」里打开了 CuePad。
2. 两台设备上的 设置 › 我的数据 ›「iCloud 同步」都会说明现状：「已同步」「正在同步…」或「没有在同步」加原因。「立即同步」再试一次。没有网络时，改动都留在本机，连上后自动上传。「别的设备已用新版，这台更新后接着同步」。
3. 「N 条记录没能同步」：点「查看」，每一条为什么、会不会自动重试都在里面。
4. 「同步已暂停，需要你决定」是说 iCloud 被清空了（在别的设备上，或在 iCloud 设置里），或 iCloud 账号换了。这台设备上的内容都还在。点「处理…」选择。
5. Mac 上要开着 CuePad，并且 设置 › 这台 Mac ›「允许手机遥控」要开着（默认开）。关着时，手机只能看、不能让它做事。

**把诊断发给我们。** CuePad 自己什么都不发给我们，发什么由你定。

1. 崩溃或卡住之后，设置 › 诊断 里会出现「上次崩溃」或「上次卡住」。点「查看」，再点「导出诊断」：它复制每次出事的要点（变成「已复制」）。要完整原文，点「分享原始文件…」。诊断这一组只在有东西可看时才出现。
2. 在 iPhone 或 iPad 上，设置 › 诊断 ›「把最近日志发到 Mac」会把 CuePad 最近 15 分钟的日志（标成私密的内容已打码）经你自己的 iCloud 送到 Mac 上的 `~/Library/Logs/CuePad`。
3. 从设置页底部的「反馈问题」，或 帮助 ›「反馈问题…」，打开 [GitHub issue](https://github.com/Suge8/CuePad/issues/new)。表单里已经填好 CuePad 版本、设备型号和系统版本。把诊断贴进去，写下你做了什么。

另见：[你的数据](your-data.zh-CN.md)（导出、删除、卸载）和 [privacy-facts](privacy-facts.md)。
