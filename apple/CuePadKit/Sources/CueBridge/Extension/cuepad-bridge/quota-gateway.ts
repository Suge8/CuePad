import { partition, type account } from "./account.ts";
import { record, type Quota, type QuotaDetails, type QuotaWindow } from "./quota.ts";

const TIMEOUT_MS = 10_000;
const UNITS: Record<string, number> = { hour: 3600, hours: 3600, day: 86_400, days: 86_400, week: 604_800, weeks: 604_800 };

/** 公共接口只给显示名；只认明确的固定周期，不用离重置还有多久反推窗口。 */
function windowsOf(value: unknown): { windows: QuotaWindow[]; values: QuotaDetails["values"] } {
	if (!Array.isArray(value)) return { windows: [], values: [] };
	const values: QuotaDetails["values"] = [];
	const windows = value.flatMap((value) => {
		const window = record(value);
		if (typeof window.name !== "string" || !window.name) return [];
		const span = typeof window.name === "string" ? /^(\d+) (hours?|days?|weeks?)$/.exec(window.name) : null;
		const resetsAt = date(window.resetsAt);
		const used = typeof window.used === "number" && Number.isFinite(window.used) && window.used >= 0 ? window.used / 100 : undefined;
		const balance = typeof window.balance === "number" && Number.isFinite(window.balance) ? window.balance : undefined;
		if (window.text || window.unlimited || balance !== undefined || !span || resetsAt === null) {
			const display = typeof window.display === "string" && window.display ? window.display : undefined;
			if (display || window.unlimited === true || balance !== undefined || (!window.text && used !== undefined)) {
				values.push({ name: window.name, ...(display ? { display } : {}),
					...(window.unlimited === true ? { unlimited: true } : balance !== undefined ? { balance, ...(typeof window.unit === "string" ? { unit: window.unit } : {}) } : !window.text && used !== undefined ? { used } : {}),
					...(resetsAt === null ? {} : { resetsAt }) });
			}
			return [];
		}
		if (used === undefined) return [];
		const seconds = Number(span[1]) * UNITS[span[2]];
		return seconds > 0 ? [{ seconds, used, resetsAt, model: null }] : [];
	});
	return { windows, values };
}

function date(value: unknown): number | null {
	if (typeof value !== "string") return null;
	const stamp = Date.parse(value) / 1000;
	return Number.isFinite(stamp) ? stamp : null;
}

/** 只问回复带过 Magpie 头的提供方（`account.ts` 的 `heardReply`）。不转发凭据到重定向，不读上游登录文件；不是约定结构（JSON 里 `data` 是数组）就报失败。 */
export async function gatewayQuotas(provider: string, resolved: Awaited<ReturnType<typeof account>>, report: (quota: Quota) => void, requestedAt = Date.now() / 1000, owners?: Record<string, number>) {
	const headers = new Headers(resolved.headers);
	headers.set("Accept", "application/json");
	const response = await fetch(`${resolved.baseUrl}/magpie/quotas`, { headers, signal: AbortSignal.timeout(TIMEOUT_MS), redirect: "manual" });
	const body = response.ok ? record(await response.json().catch(() => null)) : {};
	if (!Array.isArray(body.data)) throw new Error(`${provider}: ${response.ok ? "unrecognized quota response" : `quota HTTP ${response.status}`}`);
	const gateway = resolved.identity;
	const source = gateway.source!;
	const accounts: Quota[] = [];
	const activeScopes: string[] = [];
	for (const value of body.data) {
		const card = record(value);
		if (typeof card.provider !== "string" || !card.provider || typeof card.kind !== "string") throw new Error(`${provider}: invalid quota account`);
		const user = typeof card.user === "string" ? card.user : "";
		const name = ["Magpie", card.name ?? card.provider, card.alias || card.seat || user, card.from].filter(Boolean).join(" / ");
		const identity = { kind: gateway.kind, source, scope: partition([source, card.provider, card.kind, user || card.alias || card.seat || card.name || "", card.from ?? ""]), route: card.provider, name };
		if (activeScopes.includes(identity.scope)) throw new Error(`${provider}: ambiguous quota accounts`);
		activeScopes.push(identity.scope);
		const { windows, values } = windowsOf(card.windows);
		const details: QuotaDetails = { kind: card.kind, values,
			...(typeof card.plan === "string" && card.plan ? { plan: card.plan } : {}),
			...(typeof card.balance === "string" && card.balance ? { balance: card.balance } : {}) };
		const observedAt = date(card.readAt);
		const status = card.error ? "failed" : observedAt === null ? "unobserved"
			: windows.length || details.balance !== undefined || values.length ? "observed" : "unobserved";
		accounts.push({ provider: card.provider, account: identity, status, windows: observedAt === null ? [] : windows, complete: true,
			...(observedAt === null ? { details: { kind: details.kind, plan: details.plan, values: [] } } : { observedAt, details }) });
	}
	report({ provider, account: gateway, status: "unobserved", windows: [], complete: true, requestedAt, owners, activeScopes, accounts });
}
