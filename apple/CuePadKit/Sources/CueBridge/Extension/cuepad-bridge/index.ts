// CuePad Pi bridge extension
// 随 CuePad 分发，CuePad 托管的 Pi 启动时显式加载（--extension），请勿手改。协议见 apple/CuePadKit/Sources/CueBridge/README.md。

import fs from "node:fs";
import type { ExtensionAPI, ExtensionCommandContext, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { listen } from "./connection.ts";
import { captureDialogs, follow } from "./events.ts";
import { INTERNAL_COMMAND, modelInfo, reason, subagentsOf } from "./info.ts";
import { prioritized } from "./fast.ts";
import { carryOver, IS_HOSTED } from "./lifecycle.ts";
import { watchSession } from "./phone.ts";
import { Session, type Firecode } from "./session.ts";

const EXTENSION_VERSION = 75;

/** FireCode 的"回合之外还在等什么"（`{ on }`：`workers` 子代理在飞、`review` 主会话的审查在跑、`null` 不在等）：
 * 它判断"会话进行中"的那个事实除去回合本身的部分，由它算好发来，这里不拿它的在飞数、审查占用自己拼。不认识的值也是还在进行 */
const FIRECODE_WAITING_CHANNEL = "firecode:waiting";
/** FireCode 的子代理名册（`{ workers }`）：整份、内容变了才发，停用发空名册。不读 FireCode 的档案或会话文件 */
const FIRECODE_SUBAGENTS_CHANNEL = "firecode:subagents";
/** CuePad 在后台开新会话时经它交来认领标识，hello 里带回 */
const LAUNCH_TOKEN_ENV = "CUEPAD_LAUNCH_TOKEN";
/** CuePad 探测这台 Mac 上的 Pi 能用哪些模型时（`AgentProbe`）设置：会话一开始就把模型配置写成一行
 * `{"cuepadProbe": {model, models}}`，不连 CuePad。直接写描述符 1：RPC 模式把 `process.stdout` 改道到标准错误，护着它的协议输出。
 * 不调 `ctx.shutdown()`：RPC 模式只在读到下一条命令时才看退出请求，进程靠标准输入读到 EOF 退出 */
const PROBE_ENV = "CUEPAD_PROBE";

/** 只在 CuePad 托管的进程（`IS_HOSTED`）与探测里做事；别处加载了它（有人手工 -e）就什么都不做 */
export default function (pi: ExtensionAPI) {
	if (process.env[PROBE_ENV]) {
		pi.on("session_start", async (_event, ctx) => {
			// 没有配好密钥的模型（没登录）时 Pi 仍给出一个占位的当前模型，报成没有模型
			const { model, models } = ctx.modelRegistry.getAvailable().length > 0 ? await modelInfo(pi, ctx) : { model: null, models: [] };
			fs.writeSync(1, JSON.stringify({ cuepadProbe: { model, models } }) + "\n");
		});
		return;
	}
	if (!IS_HOSTED) return;
	/** 托管它的 CuePad 总会给（`PiPaths.launchEnvironment`）；没给时 `listen` 报错，桥停用并在 Pi 里提示 */
	const socketDirectory = process.env.CUEPAD_PI_SOCKET_DIR!;
	let launchToken: string | null = process.env[LAUNCH_TOKEN_ENV] || null;
	delete process.env[LAUNCH_TOKEN_ENV];
	/** FireCode 在本扩展实例的事件总线上发布的最新事实：它的发布与本扩展的 session_start 先后不定，所以记在实例上，由服务中的会话读取 */
	const firecode: Firecode = { waiting: null, subagents: [] };
	/**
	 * 本扩展实例此刻服务的会话，只在 RPC 会话里有。
	 * print/json 是没有输入框的运行——一次性的 pi -p，或其他扩展在同进程里开的子会话（FireCode 子代理）——这里没有它：不作为会话出现，
	 * 也不碰进程级的事（托管进程的空闲自退、退出钩子）。否则子会话一歇下就给整个进程挂上空闲自退，
	 * 指挥官与别的子代理还在做事也会被一起结束（被中止那一轮的 agent_settled 还会晚于 session_shutdown 到来，挂上的计时没人再清）。
	 */
	let live: ReturnType<typeof serve> | undefined;

	pi.events?.on(FIRECODE_WAITING_CHANNEL, (data) => {
		const { on } = (data ?? {}) as { on?: unknown };
		firecode.waiting = typeof on === "string" ? on : null;
		live?.session.commit();
	});
	pi.events?.on(FIRECODE_SUBAGENTS_CHANNEL, (data) => {
		firecode.subagents = subagentsOf((data as { workers?: unknown } | null)?.workers);
		live?.session.updateInfo({ subagents: firecode.subagents });
	});

	pi.registerCommand(INTERNAL_COMMAND, {
		description: "CuePad 内部使用：需要命令上下文的会话操作（新会话、重载、结束、克隆）",
		handler: async (action, command: ExtensionCommandContext) => {
			const session = live?.session;
			try {
				switch (action.trim()) {
					case "new": await command.newSession(); break;
					case "reload-if-idle": await live?.session.reload.ifIdle(command); break;
					case "end":
						await command.waitForIdle();
						if (!session?.lifetime.signal.aborted) process.kill(process.pid, "SIGTERM");
						break;
					case "clone": {
						const leaf = command.sessionManager.getLeafId();
						if (leaf) await command.fork(leaf, { position: "at" });
						break;
					}
				}
			} catch (error) {
				if (!session?.lifetime.signal.aborted) session?.reportFailure(reason(error));
			}
		},
	});

	pi.on("before_provider_request", (event, ctx) => (live?.session.fast ? prioritized(event.payload, ctx.model) : undefined));

	pi.on("session_start", async (_event, ctx) => {
		if (ctx.mode !== "rpc") return;
		// Pi 在 RPC 的 new_session 上连发两次 session_start（实测 1.3.0）：先收掉前一个，同一会话只留一份 socket 与事件处理
		live?.close("new");
		live = serve(ctx, launchToken);
		launchToken = null;
	});
	// Pi 没有"启动完成"的事件，最晚的是 resources_discover：全部扩展的 session_start 跑完后才发（它自己的输入再晚一步，等这个事件也处理完）。
	// 更早开门，交进来的话会带着别的扩展还没备齐的系统提示词与工具开轮，下一轮备齐了前缀又变，缓存连丢两次。
	// 排在本扩展后面的处理器在这个事件里等 I/O 时，它补的技能仍晚于开门：公开接口里没有更晚的信号。
	pi.on("resources_discover", () => live?.open());
	pi.on("session_shutdown", (event) => {
		live?.close(event.reason);
		live = undefined;
	});

	function serve(ctx: ExtensionContext, launchToken: string | null) {
		const session = new Session(pi, ctx, firecode, { extensionVersion: EXTENSION_VERSION, launchToken });
		const unsubscribe = [...follow(session), watchSession(ctx)];
		session.idleExit.follow(session.phase);
		captureDialogs(ctx.ui, session);
		let stop: ((reason: string) => void) | undefined;

		function open() {
			try {
				stop = listen(session, socketDirectory);
			} catch (error) {
				ctx.ui.notify(`CuePad bridge disabled: ${reason(error)}`, "warning");
			}
		}

		function close(why: string) {
			if (why === "reload") carryOver(ctx.sessionManager.getSessionId(), session.carried());
			session.lifetime.abort();
			for (const off of unsubscribe) off();
			session.retrying = null;
			session.starting.length = 0;
			session.pending.length = 0;
			session.idleExit.cancel();
			session.reload.close();
			session.draft.cancel();
			stop?.(why);
		}

		return { session, open, close };
	}
}
