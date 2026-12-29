import { randomUUID } from "node:crypto";
import path from "node:path";
import type { ExtensionUIContext, ExtensionUIDialogOptions } from "@earendil-works/pi-coding-agent";
import { heardReply } from "./account.ts";
import { briefSection } from "./brief.ts";
import { clip, messageText, modelInfo, preview, type Question } from "./info.ts";
import { supportsFast } from "./fast.ts";
import { omitFromContext, landed, settleRetry, withoutRetry } from "./retry.ts";
import { claudeHeaderWindows, codexWindows, record } from "./quota.ts";
import type { Session } from "./session.ts";


const QUESTION_LIMIT = 500;

export function follow(session: Session): (() => void)[] {
	const { pi, ctx, tracker, draft, pending } = session;
	const refreshContext = () => session.refreshContext();
	const finishCompaction = () => session.finishCompaction();
	return [
		pi.on("model_select", async () => {
			if (!supportsFast(ctx.model)) session.setFast(false);
			session.updateInfo(await modelInfo(pi, ctx));
			refreshContext();
		}),
		pi.on("thinking_level_select", () => session.updateInfo({ thinking: ctx.model ? pi.getThinkingLevel() : null })),
		pi.on("before_agent_start", (event) => {
			event.systemPromptOptions.sections.cuepad = briefSection(session);
			return session.refreshCommands();
		}),
		pi.on("turn_end", refreshContext),
		// 不用 `context`：它返回改过的列表时，Pi 把中途的系统消息都折回最前面（1.12.0 的 `restoreSystemMessages`），缓存全丢
		pi.on("context_with_system", (event) => ({ messages: withoutRetry(event.messages) })),
		pi.on("turn_end", omitFromContext),
		pi.on("agent_settled", refreshContext),
		pi.on("session_compact", refreshContext),
		pi.on("session_tree", () => { session.followBranch(); refreshContext(); }),
		pi.on("session_info_changed", (event) => session.updateInfo({ name: event.name ?? null })),
		pi.on("message_start", (event) => {
			if (event.message.role !== "assistant") return;
			// 同一次运行里的下一条（排队的话接着开的一轮）：上一条已经说完落库，不再是此刻在说的
			draft.restart();
		}),
		pi.on("message_end", (event) => {
			if (event.message.role === "assistant") {
				const stop = event.message.stopReason;
				tracker.finish(event.message);
				return stop === "toolUse" || stop === "aborted" || stop === "error" ? draft.clear() : draft.grow(event.message, true);
			}
			if (event.message.role === "custom") return landed(session, event.message);
			if (event.message.role !== "user") return;
			// 首条消息与 Pi 会话列表一致，不区分机器消息
			session.updateInfo({ firstMessage: session.firstMessage ?? preview(messageText(event.message)) });
			// 交出的那句落成了消息：带图时 Pi 在文字后附上图片说明，所以按开头认。
			// 交出到开轮之间（预检、Pi 查登录）别的扩展抢先开轮会认错：落成的消息不带来源，input 事件的 source 对各扩展都是
			// extension、又早于展开，Pi 没有能精确区分的字段。
			// 扩展先收到 message_end、Pi 再把同一个消息对象写进会话文件，所以 id 随消息落盘，对话（读会话文件）据此认出它
			const found = session.landed(messageText(event.message));
			if (!found) return;
			const { said, opens } = found;
			if (said.id) Object.assign(event.message, { cuepadDelivery: said.id });
			if (!opens) return;
			if (said.id) {
				session.openRound({ delivery: said.id, cue: said.cue });
				session.commit();
			}
			said.ack?.({ ok: true });
			session.submitPending();
		}),

		// FireCode 交回子代理结果、审查交回发现时，它在等的在这之后、agent_start 之前就没了，从这里接上，连续处理才不会在交接处断开。
		// 自己交出的话从 agent_start 起算：Pi 在 input 之后才查模型与登录，拒收了这里就会一直报工作中
		pi.on("input", (event) => {
			if (event.source !== "extension") session.openRound();
			if (!session.awaits(event.text)) tracker.active = true;
			session.commit();
		}),
		pi.on("agent_start", () => {
			const command = session.commanding.getStore();
			if (command?.opener) {
				session.openRound(command.opener);
				command.opener = null;
			}
			tracker.active = true;
			tracker.settled = null;
			tracker.outcome = { kind: "idle" };
			tracker.stopped = false;
			session.commit();
			draft.clear();
			session.joinHeld();
			session.submitPending();
		}),
		pi.on("turn_start", (event) => {
			session.turnSince = event.timestamp;
			session.commit();
		}),
		pi.on("message_update", (event) => {
			const type = event.assistantMessageEvent.type;
			if (type === "text_delta") draft.grow(event.message);
			if (type === "toolcall_start") draft.close();
		}),
		pi.on("tool_execution_start", (event) => { tracker.tools.set(event.toolCallId, { name: event.toolName, detail: toolDetail(event.args) }); session.commit(); }),
		pi.on("tool_execution_end", (event) => { tracker.tools.delete(event.toolCallId); session.commit(); }),
		pi.on("ui_prompt_start", (event) => {
			tracker.prompt = { title: event.title };
			const question = session.asking ?? { id: null, kind: event.kind, text: event.title ?? "", options: [] };
			session.updateInfo({ question: { id: question.id, kind: question.kind, text: clip(question.text, QUESTION_LIMIT) ?? "", options: question.options } });
			session.commit();
		}),
		pi.on("ui_prompt_end", () => {
			tracker.prompt = null;
			session.asking = null;
			session.updateInfo({ question: null });
			session.commit();
		}),
		pi.on("session_before_compact", () => {
			session.beforeCompaction = { phase: session.phase, since: session.since, busySince: session.busySince };
			tracker.compacting = true;
			session.commit();
		}),
		pi.on("session_compact", finishCompaction),
		pi.on("session_compact_failed", (event) => session.finishCompaction(event.aborted ? undefined : event.errorMessage)),
		// 被停下的一轮有时以 error 结束（Pi 1.2 在工具被中止后再请求模型、请求因中止失败时记成 error）：只认确定的事实——
		// 这一轮收到过停止、或这一轮的中止信号已触发——按被停下报，不看错误文案
		pi.on("agent_end", (event, context) => {
			const last = event.messages.findLast((m) => m.role === "assistant");
			if (last) tracker.finish(last, context.signal?.aborted === true);
		}),
		// 订阅额度随每次回复带回来（零额外请求）：Claude 在响应头里，Codex 在流里的 codex.rate_limits 事件里；是不是 Magpie 也只看回复头
		pi.on("after_provider_response", (event, context) => {
			const provider = context.model?.provider;
			if (provider && heardReply(provider, event.status, event.headers)) void session.followGateway(provider);
			if (provider === "anthropic") session.observeQuota(provider, claudeHeaderWindows(event.headers), false);
		}),
		pi.on("provider_stream_event", (event) => {
			const data = record(event.data);
			if (event.provider !== "openai-codex" || data.type !== "codex.rate_limits") return;
			session.observeQuota(event.provider, codexWindows(record(data.rate_limits), "primary", "secondary", "window_minutes", 60), true);
		}),
		pi.on("agent_settled", () => {
			settleRetry(session);
			// 还有话等着：被它停下的这一轮不算歇下，接着就是它开的那一轮（`submitPending`）
			tracker.active = pending.length > 0;
			tracker.tools.clear();
			tracker.settled = tracker.active ? null : tracker.outcome;
			session.commit();
			session.submitPending();
		}),
	];
}

const DETAIL_LIMIT = 120;

export type State =
	| { kind: "idle" }
	/** 工作中、没在调工具：正在出字也算（正在说的话另走 `draft`） */
	| { kind: "thinking" }
	| { kind: "tool"; tool: string; detail?: string }
	/** 回合歇了，在等子代理交回 */
	| { kind: "delegating" }
	/** 回合歇了，交付的东西在被审查（FireCode 的 /fire-review）：审出问题会叫醒它接着改 */
	| { kind: "reviewing" }
	| { kind: "compacting" }
	| { kind: "waiting_user"; title?: string }
	| { kind: "error"; error: string };

/** 事件只更新变量，对外状态只由 derive() 推导。 */
export class StateTracker {
	active = false;
	tools = new Map<string, { name: string; detail?: string }>();
	prompt: { title?: string } | null = null;
	/** 完成的助手消息记录结果（部分失败没有 agent_end），agent_settled 才生效。 */
	outcome: State = { kind: "idle" };
	stopped = false;
	settled: State | null = null;
	compacting = false;

	finish(message: { stopReason: string; errorMessage?: string }, aborted = false) {
		if (message.stopReason === "error" && !this.stopped && !aborted) this.outcome = { kind: "error", error: message.errorMessage ?? "unknown" };
		else if (message.stopReason === "length") this.outcome = { kind: "error", error: "max_output_tokens" };
		else this.outcome = { kind: "idle" };
	}

	/** `waiting`：FireCode 报的回合之外还在等什么（`index.ts`） */
	derive(waiting: string | null): State {
		if (this.prompt) return { kind: "waiting_user", title: this.prompt.title };
		if (this.compacting) return { kind: "compacting" };
		if (this.active) {
			if (this.tools.size > 0) {
				const latest = [...this.tools.values()].at(-1)!;
				return { kind: "tool", tool: latest.name, detail: latest.detail };
			}
			return { kind: "thinking" };
		}
		if (waiting) return { kind: waiting === "review" ? "reviewing" : "delegating" };
		return this.settled ?? { kind: "idle" };
	}
}

export type Phase = "working" | "waiting" | "error" | "idle";

export type Clock = { phase: Phase; since: number; busySince: number | null };

/** 粗状态：计时只在它变化、他又说了一句（`openRound`）时动，思考、工具、等子代理、等审查之间切换不算。 */
export function phaseOf(state: State): Phase {
	switch (state.kind) {
		case "thinking": case "tool": case "delegating": case "reviewing": case "compacting": return "working";
		case "waiting_user": return "waiting";
		case "error": return "error";
		default: return "idle";
	}
}

/** 只上报一句话摘要，不上报完整参数。 */
function toolDetail(args: Record<string, unknown> | undefined): string | undefined {
	const raw = typeof args?.command === "string" ? args.command
		: typeof args?.pattern === "string" ? args.pattern
		: typeof args?.path === "string" ? path.basename(args.path) : undefined;
	const line = raw?.split("\n").map((l) => l.trim()).find((l) => l.length > 0);
	if (!line) return undefined;
	const chars = Array.from(line);
	return chars.length <= DETAIL_LIMIT ? line : chars.slice(0, DETAIL_LIMIT - 1).join("") + "…";
}

const CAPTURED = Symbol("cuepad.captured");
type DialogMethod = (...args: unknown[]) => unknown;

/** 正在弹出的对话框（最外层）。ui_prompt_start 只带标题，说明与选项要在调用时记下 */
export type Asking = Question & { settle?: (value: unknown) => void; dismiss?: () => void };

/** 包装所有扩展共用的 ui 对象上的对话框方法（Pi 每次绑定界面都换新对象，session_start 前绑定）。
 * 从 CuePad 作答时先记下答案再 abort：Pi 的界面随之收起（TUI 隐藏选择器，RPC 删掉待答请求），
 * 原调用按"取消"结束，包装把它换成我们的答案交回调用方。 */
export function captureDialogs(context: ExtensionUIContext, session: { asking: Asking | null }) {
	const ui = context as unknown as Record<string, DialogMethod | undefined> & { [CAPTURED]?: true };
	if (ui[CAPTURED]) return;
	ui[CAPTURED] = true;
	/** `optionsAt`：对话框选项参数（含 signal）的位置；没有的（editor）不能从外面收起，只记文案 */
	const wrap = (method: string, kind: string, optionsAt: number | null, describe: (args: unknown[]) => { lines: unknown[]; options?: unknown }) => {
		const original = ui[method];
		if (typeof original !== "function") return;
		ui[method] = (...args) => {
			// 嵌套弹窗只算最外层，与 ui_prompt_start 一致
			if (session.asking) return original.apply(ui, args);
			const { lines, options } = describe(args);
			const question: Question = {
				id: optionsAt === null ? null : randomUUID(),
				kind,
				text: lines.filter((line): line is string => typeof line === "string" && line.length > 0).join("\n"),
				options: Array.isArray(options) ? options.filter((option): option is string => typeof option === "string") : [],
			};
			if (optionsAt === null) {
				session.asking = question;
				return original.apply(ui, args);
			}
			const own = new AbortController();
			const callerOptions = args[optionsAt] as ExtensionUIDialogOptions | undefined;
			const caller = callerOptions?.signal;
			let answer: { value: unknown } | undefined;
			session.asking = { ...question, settle: (value) => { answer = { value }; own.abort(); }, dismiss: () => own.abort() };
			const call = [...args];
			call[optionsAt] = { ...callerOptions, signal: caller ? AbortSignal.any([caller, own.signal]) : own.signal };
			return Promise.resolve(original.apply(ui, call)).then((value: unknown) => (answer ? answer.value : value));
		};
	};
	wrap("select", "select", 2, ([title, options]) => ({ lines: [title], options }));
	wrap("confirm", "confirm", 2, ([title, message]) => ({ lines: [title, message] }));
	wrap("input", "text", 2, ([title]) => ({ lines: [title] }));
	wrap("editor", "editor", null, ([title]) => ({ lines: [title] }));
}
