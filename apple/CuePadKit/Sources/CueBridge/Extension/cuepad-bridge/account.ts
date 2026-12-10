import { createHash } from "node:crypto";
import type { ExtensionContext } from "@earendil-works/pi-coding-agent";

export type Account = { kind: "oauth" | "apiKey"; scope: string | null; source?: string; route?: string; name?: string };
export type Model = NonNullable<ExtensionContext["model"]>;

export function partition(value: unknown): string {
	return createHash("sha256").update(JSON.stringify(value)).digest("hex");
}

/** Magpie 在它转发的每个回复上带 `X-Magpie-Provider`（它对外文档里 "Every reply names who answered"）：提供方是不是 Magpie 只听这次进程里它最近一次成功的回复，
 * 见到就是、没有就不是。还没成功回复过的不知道（`heardFrom` 为假）：不为认它去问任何地址，也不跨进程记。 */
const heard = new Map<string, boolean>();

export const heardFrom = (provider: string) => heard.has(provider);

/** 这次回复让提供方第一次有了结论，或改变了它是不是 Magpie 时为真。 */
export function heardReply(provider: string, status: number, headers: Record<string, string>): boolean {
	if (status < 200 || status >= 300) return false;
	const magpie = "x-magpie-provider" in headers;
	if (heard.get(provider) === magpie) return false;
	heard.set(provider, magpie);
	return true;
}

export type Proof = { provider: string; id: string; account: Account; at: number };
/** 这个会话解析成功过的每个模型最近一次的证明。只用来让 CuePad 决定保留哪些记录（`proofsOf`），不拿来关联额度或归属任何报告：那只认这一次解析的结果。 */
const proofs = new WeakMap<ExtensionContext["modelRegistry"], Map<string, Proof & { order: number }>>();
let resolutions = 0;
const modelKey = (model: Model) => JSON.stringify([model.provider, model.id]);

export function proofsOf(ctx: ExtensionContext): Proof[] {
	return [...proofs.get(ctx.modelRegistry)?.values() ?? []].map(({ provider, id, account, at }) => ({ provider, id, account, at }));
}

/** 请求路线与认证只问宿主。只把不可逆分区交给 App。 */
export async function account(ctx: ExtensionContext, model: Model) {
	const order = ++resolutions, at = Date.now() / 1000;
	const resolved = await ctx.modelRegistry.getApiKeyAndHeaders(model);
	if (!resolved.ok) throw new Error(`${model.provider}: authorization unavailable`);
	const baseUrl = (resolved.baseUrl ?? model.baseUrl).replace(/\/+$/, "");
	const headers = new Headers();
	const kind = ctx.modelRegistry.isUsingOAuth(model) ? "oauth" : "apiKey";
	if (resolved.apiKey) {
		if (model.api === "anthropic-messages" && kind === "apiKey") headers.set("x-api-key", resolved.apiKey);
		else headers.set("Authorization", `Bearer ${resolved.apiKey}`);
	}
	for (const [key, value] of Object.entries({ ...model.headers, ...resolved.headers })) {
		if (value === null) headers.delete(key); else headers.set(key, value);
	}
	const scope = partition([baseUrl, [...headers].sort()]);
	const gateway = heard.get(model.provider) === true;
	const identity: Account = gateway ? { kind, scope, source: scope, name: "Magpie" } : { kind, scope };
	let proven = proofs.get(ctx.modelRegistry);
	if (!proven) proofs.set(ctx.modelRegistry, proven = new Map());
	if ((proven.get(modelKey(model))?.order ?? 0) < order) proven.set(modelKey(model), { order, provider: model.provider, id: model.id, account: identity, at });
	return { identity, baseUrl, headers, gateway };
}

export function unresolvedAccount(ctx: ExtensionContext, model: Model): Account {
	return { kind: ctx.modelRegistry.isUsingOAuth(model) ? "oauth" : "apiKey", scope: null };
}
