import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import type { ExtensionContext } from "@earendil-works/pi-coding-agent";

export type Account = { kind: "oauth" | "apiKey"; scope: string | null; source?: string; route?: string; name?: string };
export type Model = NonNullable<ExtensionContext["model"]>;

export function partition(value: unknown): string {
	return createHash("sha256").update(JSON.stringify(value)).digest("hex");
}

const NATIVE_URLS: Record<string, string> = {
	anthropic: "https://api.anthropic.com", "openai-codex": "https://chatgpt.com/backend-api", openai: "https://api.openai.com/v1",
};

/** 第三方地址是不是 Magpie 网关，只认它在 `<baseUrl>/magpie/quotas` 用约定的结构答过（`quota-gateway.ts`）；有了结论的不再问。
 * 判定按授权分区（`scope`：实际地址加认证头，同一地址换一套凭据另算）各写一个文件，放在 CuePad 给的 socket 目录：
 * 各个 Pi 进程共用，开机清掉，各写各的不用锁。没问过、还没结论（或探测里没有这个目录）为 undefined。 */
function verdictFile(scope: string): string | null {
	const directory = process.env.CUEPAD_PI_SOCKET_DIR;
	return directory ? path.join(directory, `gateway-${scope.slice(0, 32)}`) : null;
}

export function gatewayVerdict(scope: string): boolean | undefined {
	const file = verdictFile(scope);
	if (!file || !fs.existsSync(file)) return undefined;
	return fs.readFileSync(file, "utf8") === "1";
}

export function rememberGateway(scope: string, gateway: boolean) {
	const file = verdictFile(scope);
	if (file) fs.writeFileSync(file, gateway ? "1" : "0");
}

export function gatewayIdentity(identity: Account): Account {
	return { kind: identity.kind, scope: identity.scope, source: identity.scope!, name: "Magpie" };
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
	const gateway = baseUrl === NATIVE_URLS[model.provider] ? false : gatewayVerdict(scope);
	const identity: Account = gateway ? gatewayIdentity({ kind, scope }) : { kind, scope };
	let proven = proofs.get(ctx.modelRegistry);
	if (!proven) proofs.set(ctx.modelRegistry, proven = new Map());
	if ((proven.get(modelKey(model))?.order ?? 0) < order) proven.set(modelKey(model), { order, provider: model.provider, id: model.id, account: identity, at });
	return { identity, baseUrl, headers, gateway };
}

export function unresolvedAccount(ctx: ExtensionContext, model: Model): Account {
	return { kind: ctx.modelRegistry.isUsingOAuth(model) ? "oauth" : "apiKey", scope: null };
}
