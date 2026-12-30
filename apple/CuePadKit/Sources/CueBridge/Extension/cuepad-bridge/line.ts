// 写一行字（CuePad 的 `line` 命令：起名、写做到哪了）：写什么由 `instructions` 定，只回不写。
// 回的是模型的原话：取哪一行、截多长、空的算不算失败只在 CuePad 一侧（`OneLiner.cleaned`）。
// 用他在设置里点的模型；没点，或点的此刻用不了，只在会话此刻用的那一家里挑最便宜的：没点过名就不把数据发给别家。

import type { ExtensionContext } from "@earendil-works/pi-coding-agent";
import type { Ack, Session } from "./session.ts";

type Model = NonNullable<ExtensionContext["model"]>;
type Thinking = NonNullable<NonNullable<Parameters<ExtensionContext["modelRegistry"]["streamSimple"]>[2]>["reasoning"]>;

// 思考也算在里面：只按那一行字给，想了几句就截断，整次算失败
const MAX_TOKENS = 2000;

const price = (model: Model) => model.cost.input + model.cost.output;

// 一个 provider 底下可能是许多家：GitHub Copilot 的几家走不同的接口，OpenRouter、magpie 这类网关的模型 id 写成 `哪一家/模型`
const vendor = (model: Model) => `${model.provider} ${model.api} ${model.id.slice(0, model.id.lastIndexOf("/") + 1)}`;

// 免费的（同一家的 `:free`、网关自带的）常拿内容去训练、又常被限流：会话用的是收费的就不挑它
function cheapest(ctx: ExtensionContext, available: Model[]): Model | undefined {
	const current = ctx.model;
	if (!current || price(current) === 0) return current;
	const mine = available.filter((model) => vendor(model) === vendor(current) && price(model) > 0);
	return mine.reduce((best, model) => (price(model) < price(best) ? model : best), current);
}

export async function handleLine(session: Session, command: Record<string, unknown>, ack: Ack, reject: (error: string) => void) {
	const { ctx } = session;
	const { instructions, text, timeoutMs } = command;
	const chosen = command.model as { provider: string; id: string } | undefined;
	if (typeof instructions !== "string" || typeof text !== "string" || !text.trim() || typeof timeoutMs !== "number") {
		return reject("bad_request");
	}
	const available = ctx.modelRegistry.getAvailable();
	const model = available.find((model) => model.provider === chosen?.provider && model.id === chosen?.id) ?? cheapest(ctx, available);
	if (!model) return reject("no_model");
	const signal = AbortSignal.any([AbortSignal.timeout(timeoutMs), session.lifetime.signal]);
	const reply = await ctx.modelRegistry.streamSimple(
		model,
		{ systemPrompt: instructions, messages: [{ role: "user", content: [{ type: "text", text }], timestamp: Date.now() }] },
		{ signal, maxTokens: MAX_TOKENS, cacheRetention: "none", reasoning: model.reasoning ? (command.thinking as Thinking | undefined) : undefined },
	).result();
	if (reply.stopReason !== "stop") return reject(`failed: ${reply.errorMessage ?? reply.stopReason}`);
	ack({ ok: true, line: reply.content.flatMap((block) => (block.type === "text" ? [block.text] : [])).join("") });
}
