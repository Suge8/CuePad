import { SettingsManager, type ExtensionAPI, type ExtensionContext, type SessionEntry } from "@earendil-works/pi-coding-agent";
import { account, proofsOf, unresolvedAccount, type Account, type Proof } from "./account.ts";
import { supportsFast } from "./fast.ts";

/** 切换会话、新会话、重载、克隆这类需要"命令上下文"的操作只能在命令处理函数里做，所以本扩展注册这一条内部命令 `/cuepad <动作>`。它不列进给手机的清单。 */
export const INTERNAL_COMMAND = "cuepad";
/** skill 的说明可以很长，清单随会话记录同步，只要够选命令用 */
const COMMAND_DESCRIPTION_LIMIT = 120;
/** Pi 内置斜杠命令里能在非 TUI 下执行的（其余是终端里的选择器、弹窗或只往终端打印，没有对应接口，不列）。名字、说明与 Pi 的 `/` 菜单一致。 */
export const BUILTIN_COMMANDS = [
	{ name: "compact", description: "压缩当前上下文，可附上说明", hint: "[说明]" },
	{ name: "name", description: "设置会话名", hint: "<名字>", required: true },
	{ name: "model", description: "换模型", hint: "<提供方/模型>", required: true },
	{ name: "thinking", description: "设置思考强度", hint: "<强度>", required: true },
	{ name: "new", description: "开一个新会话" },
	{ name: "clone", description: "在当前位置复制出一个新会话" },
	{ name: "reload", description: "重新载入扩展、skill、提示词模板与上下文文件" },
] as const;
export type BuiltinCommand = (typeof BUILTIN_COMMANDS)[number];
const SUBAGENT_ACTION_LIMIT = 120;

/** 包本身不导出这个类型 */
type ThinkingLevel = ReturnType<ExtensionAPI["getThinkingLevel"]>;
type Model = NonNullable<ExtensionContext["model"]>;
/** 与 pi-ai 的 `ModelThinkingLevel` 同一份，由弱到强 */
const THINKING_LEVELS: readonly ThinkingLevel[] = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];

export function isThinkingLevel(value: unknown): value is ThinkingLevel {
	return THINKING_LEVELS.some((level) => level === value);
}

/** 手机上看的一个子代理：`state` 是 FireCode 名册的状态原文，时刻是毫秒，
 * `model` 是名册里的模型原子（`provider/model`） */
export type Subagent = {
	name: string;
	role: string;
	state: string;
	action: string;
	startedAt: number | null;
	settledAt: number | null;
	model: string | null;
};

/** FireCode 名册里的一项：来自另一个扩展发布的事件，字段类型没有保证 */
type Worker = Partial<Record<"name" | "role" | "state" | "action" | "startedAt" | "settledAt" | "model", unknown>>;

export function subagentsOf(workers: unknown): Subagent[] {
	if (!Array.isArray(workers)) return [];
	return workers.map((worker: Worker) => ({
		name: String(worker.name),
		role: String(worker.role),
		state: String(worker.state),
		action: clip(String(worker.action ?? ""), SUBAGENT_ACTION_LIMIT) ?? "",
		startedAt: typeof worker.startedAt === "number" ? worker.startedAt : null,
		settledAt: typeof worker.settledAt === "number" ? worker.settledAt : null,
		model: typeof worker.model === "string" && worker.model ? worker.model : null,
	}));
}

/** `name` 与 `firstMessage`：CuePad 据此按 Pi 会话列表的规则显示会话；其余是近况 */
export type Info = {
	name: string | null; firstMessage: string | null; question: Question | null;
	subagents: Subagent[];
	model: ReturnType<typeof describeModel> | null; thinking: ThinkingLevel | null; fast: boolean; models: ReturnType<typeof describeModel>[];
	/** 含模型范围外的、额度查询解析到的授权（`proofsOf`）：不进模型表、不同步 */
	proofs: Proof[];
	/** 已用 token 在压缩后到下一次回答前未知，为 null；`compactAt` 是自动压缩线，关了自动压缩为 null */
	context: { tokens: number | null; window: number; compactAt: number | null } | null;
	commands: CommandInfo[];
};
type CommandInfo = { name: string; description: string | null; source: "builtin" | "extension" | "prompt" | "skill"; hint: string | null };
/** `id` 为 null 的弹窗（多行编辑、自定义界面）CuePad 答不了：托管的 Pi 没有界面，只能结束这个会话 */
export type Question = { id: string | null; kind: string; text: string; options: string[] };

/** 会话里第一条用户消息（按文件顺序，与 Pi 会话列表一致）。 */
export function firstUserMessage(entries: SessionEntry[]): string | null {
	for (const entry of entries) {
		if (entry.type !== "message" || entry.message.role !== "user") continue;
		const text = messageText(entry.message);
		if (text) return preview(text);
	}
	return null;
}

/** 与 pi-ai 的 `getSupportedThinkingLevels` 同一规则（只读模型的公开字段，不引入对 pi-ai 的依赖）。
 * 设置时 Pi 本来就会按模型夹取，这里只决定给手机列哪些。 */
function thinkingLevels(model: Model): ThinkingLevel[] {
	if (!model.reasoning) return ["off"];
	return THINKING_LEVELS.filter((level) => {
		const mapped = model.thinkingLevelMap?.[level];
		if (mapped === null) return false;
		return level === "xhigh" || level === "max" ? mapped !== undefined : true;
	});
}

function describeModel(model: Model, account: Account | null) {
	return { account, provider: model.provider, id: model.id, name: model.name ?? model.id, thinking: thinkingLevels(model), images: model.input.includes("image"), supportsFast: supportsFast(model), price: model.cost.input + model.cost.output };
}

/** 与 Pi 的 /model 同一份候选。 */
function modelChoices(ctx: ExtensionContext): Model[] {
	const scoped = (ctx.scopedModels ?? []).map((entry) => entry.model);
	const choices = scoped.length > 0 ? scoped : ctx.modelRegistry.getAvailable();
	const current = ctx.model;
	return current && !choices.some((m) => m.provider === current.provider && m.id === current.id) ? [...choices, current] : choices;
}

export async function modelInfo(pi: ExtensionAPI, ctx: ExtensionContext): Promise<Pick<Info, "model" | "thinking" | "models" | "proofs">> {
	const choices = modelChoices(ctx);
	const current = ctx.model;
	const key = (model: Model) => JSON.stringify([model.provider, model.id]);
	const accounts = new Map<string, Account>();
	const resolve = async (model: Model) => {
		try { accounts.set(key(model), (await account(ctx, model)).identity); }
		catch (error) {
			if (model === current) ctx.ui.notify(`CuePad：无法读取 ${model.provider} 的授权身份：${reason(error)}`, "warning");
			accounts.set(key(model), unresolvedAccount(ctx, model));
		}
	};
	// 先解析当前模型；同提供方的其余模型随后共用它刚续期的凭据，照样解析，CuePad 才认得出换掉的账号与令牌（`CueStore.retainQuotaSources`）。
	// 其他提供方的 OAuth 只读认证种类，避免它们的续期网络挡住当前会话。
	if (current) await resolve(current);
	await Promise.all(choices.filter((model) => !current || key(model) !== key(current)).map(async (model) => {
		if (model.provider !== current?.provider && ctx.modelRegistry.isUsingOAuth(model)) accounts.set(key(model), unresolvedAccount(ctx, model));
		else await resolve(model);
	}));
	const describe = (model: Model) => describeModel(model, accounts.get(key(model)) ?? null);
	return {
		model: current ? describe(current) : null,
		thinking: current ? pi.getThinkingLevel() : null,
		models: choices.map(describe),
		proofs: proofsOf(ctx),
	};
}

export function contextInfo(pi: ExtensionAPI, ctx: ExtensionContext): Pick<Info, "context"> {
	const usage = ctx.getContextUsage();
	return { context: usage ? { tokens: usage.tokens, window: usage.contextWindow, compactAt: compactAt(pi, ctx, usage.contextWindow) } : null };
}

/** Pi 自己的规则：用到窗口减预留就压缩（compaction.ts 的 shouldCompact）；预留经 Pi 自己的解析（这个模型的覆盖、一般设置、缺省）
 * 取它合并好的设置（含项目里的）。设置写错时解析抛错，Pi 自己压缩时也报这个错，这里不报压缩线 */
function compactAt(pi: ExtensionAPI, ctx: ExtensionContext, window: number): number | null {
	try {
		const compaction = SettingsManager.inMemory(pi.getSettings()).getCompactionSettings(ctx.model);
		return compaction.enabled && window > compaction.reserveTokens ? window - compaction.reserveTokens : null;
	} catch {
		return null;
	}
}

/** 内置先匹配（与 Pi 的终端一致），同名的扩展命令用不到，不列。 */
export function commandInfo(pi: ExtensionAPI): Pick<Info, "commands"> {
	const builtin: CommandInfo[] = BUILTIN_COMMANDS.map((c) => ({
		name: c.name, description: c.description, source: "builtin", hint: "hint" in c ? c.hint : null,
	}));
	const taken = new Set<string>([INTERNAL_COMMAND, ...BUILTIN_COMMANDS.map((c) => c.name)]);
	const resources: CommandInfo[] = pi.getCommands().filter((c) => !taken.has(c.name)).map((c) => ({
		name: c.name, description: clip(String(c.description ?? "").replace(/\s+/g, " "), COMMAND_DESCRIPTION_LIMIT), source: c.source, hint: null,
	}));
	return { commands: [...builtin, ...resources] };
}

/** 会话里有没有 CuePad 以这个投送编号交来的那句（落成时记在消息上，见 `events.ts`） */
export function hasLanded(ctx: ExtensionContext, delivery: string): boolean {
	return ctx.sessionManager.getEntries().some((entry) => entry.type === "message" && "cuepadDelivery" in entry.message && entry.message.cuepadDelivery === delivery);
}

export async function findModel(ctx: ExtensionContext, reference: string): Promise<Model | undefined> {
	const slash = reference.indexOf("/");
	const exact = slash > 0 ? await registeredModel(ctx, reference.slice(0, slash), reference.slice(slash + 1)) : undefined;
	if (exact) return exact;
	const byId = modelChoices(ctx).filter((m) => m.id === reference);
	return byId.length === 1 ? byId[0] : undefined;
}

/** Pi 起进程时读 models.json，之后等到 /reload 才重读：会话开着时才加进去的，登记表里没有，从磁盘重读一次再找。 */
export async function registeredModel(ctx: ExtensionContext, provider: string, id: string): Promise<Model | undefined> {
	const known = ctx.modelRegistry.find(provider, id);
	if (known) return known;
	await ctx.modelRegistry.refresh({ allowNetwork: false });
	return ctx.modelRegistry.find(provider, id);
}

/** 上报首条用户消息的字符数上限：它只用来当单行显示名，界面与 Pi 自己的会话列表都只显示一行，
 * 不必把可能几 MB 的首条消息（贴入的日志、代码）在每次连接与同步时传来传去。截断以 CueBridge 的 `SessionName.firstMessageLimit` 为准（同一个数），这里只为少传。 */
const FIRST_MESSAGE_LIMIT = 200;

export function reason(error: unknown): string {
	return error instanceof Error ? error.message : String(error);
}

/** 文字块用空格连接，与 Pi 会话列表取首条消息的方式一致。 */
export function messageText(message: object): string {
	const content = "content" in message ? message.content : undefined;
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	return content.filter((block) => block?.type === "text").map((block) => block.text).join(" ");
}

/** 文字块按换行连接，与对话读会话文件取回答的规则一致（CueBridge 的 `History`）。 */
export function replyText(message: object): string {
	const content = "content" in message && Array.isArray(message.content) ? message.content : [];
	return content.filter((block) => block?.type === "text").map((block) => block.text).join("\n");
}

export function preview(text: string): string | null {
	return text ? Array.from(text).slice(0, FIRST_MESSAGE_LIMIT).join("") : null;
}

/** 空文字为 null。 */
export function clip(text: string, limit: number): string | null {
	const chars = Array.from(text.trim());
	if (chars.length === 0) return null;
	return chars.length <= limit ? chars.join("") : chars.slice(0, limit - 1).join("") + "…";
}
