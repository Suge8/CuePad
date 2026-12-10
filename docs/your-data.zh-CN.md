# 你的数据

**导出。** 设置 › 我的数据 ›「导出…」把全部内容写成一个普通文件夹：每个项目一个文件夹，任务是一份 Markdown 勾选清单，每条灵感一个 Markdown 文件，附件是原文件。iPhone 与 iPad 上得到一个 .zip，存到「文件」或分享出去。会话的对话记录在各家 Agent 自己的文件里（`~/.claude`、`~/.codex`…），不在导出里。

**删除全部数据。** 设置 › 我的数据 ›「删除…」删掉这台设备上的资料库、附件与日志，以及你 iCloud 里 CuePad 的全部记录。别的设备下次同步时会停下，问你是跟着清空，还是把它那一份传回去；不会自己清空，也不会自己传回去。

**在 Mac 上卸载。** 设置 › 这台 Mac ›「移除 CuePad 装的东西」会列出并移除 CuePad 装的东西。想连数据一起删，先用上面的「删除…」，然后把 CuePad 拖进废纸篓。

你的数据在这几个固定位置，「删除…」会删掉：

- 资料库：`~/Library/Application Support/CuePad/`
- 附件：`~/Library/Caches/CuePadAttachments/`
- 别的设备送来的日志：`~/Library/Logs/CuePad/`

偏好设置（`~/Library/Preferences/com.sugeh.cuepad.plist`）留着，不想要就手动删这个文件。`~/CuePad/` 下的项目文件夹是你的文件，不碰。
