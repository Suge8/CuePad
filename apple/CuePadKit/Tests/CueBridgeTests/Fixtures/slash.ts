// 测试用：证明经桥发出的斜杠命令确实被 Pi 当命令执行（而不是当普通文字发给模型）。
export default function (pi: any) {
	pi.registerCommand("shout", {
		description: "test: shout the arguments",
		handler: async (args: string, ctx: any) => {
			ctx.ui.notify(`shout:${args}`, "info");
		},
	});
	// 会开一轮的命令（FireCode 的 `/goal`、审查都这样开）：先等别的，再投一条自定义消息
	pi.registerCommand("kick", {
		description: "test: start a turn",
		handler: async (args: string) => {
			await new Promise((resolve) => setTimeout(resolve, 20));
			pi.sendMessage({ customType: "kick", content: `KICKED ${args}`, display: true }, { triggerTurn: true });
		},
	});
}
