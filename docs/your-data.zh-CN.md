# 你的数据

**导出。** 设置 › 我的数据 ›「导出…」把全部内容写成一个普通文件夹：每个项目一个文件夹，任务是一份 Markdown 勾选清单，每条灵感一个 Markdown 文件，附件是原文件。iPhone 与 iPad 上得到一个 .zip，存到「文件」或分享出去。会话的对话记录在各家 Agent 自己的文件里（`~/.claude`、`~/.codex`…），不在导出里。

**删除全部数据。** 设置 › 我的数据 ›「删除…」删掉这台设备上的资料库、附件与日志；这台在同步时，连同你 iCloud 里 CuePad 的全部记录（没在同步时只删这台，iCloud 里的要在登着那个账号的设备上再删一次）。只留下几台设备互相找到对方用的那把密钥：一串随机数，不含你的内容。别的设备下次同步时会停下，问你是跟着清空，还是把它那一份传回去；不会自己清空，也不会自己传回去。

**在 Mac 上卸载。** 设置 › 这台 Mac ›「移除 CuePad 装的东西」移除 CuePad 往系统里装的两样：`~/.local/bin` 里 `cuepad` 命令的链接和登录项。想连数据一起删，先用上面的「删除…」，然后把 CuePad 拖进废纸篓。

如果你整理过技能与规则（在「技能与规则」页或首次设置里点过「一键整理」），整理结果留着，因为你的 Agent 现在靠它读到技能和规则：各家技能目录里指向 `~/.agents/skills` 的链接（如 `~/.claude/skills`）、共享的规则文件 `~/.config/agents/AGENTS.md`、各家链到它的规则文件（如 `~/.claude/rules/AGENTS.md`）。想手动撤掉：删掉这些链接，把共享那份拷回你想放的位置，被并掉的原文件从废纸篓放回。

你的数据在这几个固定位置，「删除…」会删掉：

- 资料库：`~/Library/Application Support/CuePad/`
- 附件：`~/Library/Caches/CuePadAttachments/`
- 别的设备送来的日志：`~/Library/Logs/CuePad/`

偏好设置（`~/Library/Preferences/com.sugeh.cuepad.plist`）留着，不想要就手动删这个文件。`~/CuePad/` 下的项目文件夹是你的文件，不碰。
