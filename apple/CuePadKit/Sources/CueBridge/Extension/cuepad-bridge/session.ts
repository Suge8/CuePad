import { AsyncLocalStorage } from "node:async_hooks";
import type net from "node:net";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { account } from "./account.ts";
import { Draft } from "./draft.ts";
import { phaseOf, StateTracker, type Asking, type Clock, type Phase } from "./events.ts";
import { commandInfo, contextInfo, firstUserMessage, hasLanded, INTERNAL_COMMAND, modelInfo, reason, type Info, type Subagent } from "./info.ts";
import { IdleExit, SelfReload, takeCarried, type Carried } from "./lifecycle.ts";
import { preflight } from "./preflight.ts";
import { QuotaFetcher, type Quota, type QuotaWindow } from "./quota.ts";

type UserContent = Parameters<ExtensionAPI["sendUserMessage"]>[0];
export type Ack = (fields: object) => void;
/** 一句要开新一轮的话。`text` 是认它的文字：会话里落成的那条用户消息据此认出（`landed`）。`note` 紧跟着它交，只给 Agent 看，对话里不摆。 */
type Said = { content: UserContent; expand: boolean; text: string; note?: string; id?: string; ack?: Ack; cue: boolean };
/** 开这一轮的那句：CuePad 交的话落成消息时记下（`landed`），扩展命令在它开出第一轮时记下（`commanding`）；之后不经 CuePad 开的轮（FireCode 交回、重试）沿用，
 * 并进来的（`joining`）不换它。 */
export type Opener = { delivery: string; cue: boolean };
export type Firecode = { waiting: string | null; subagents: Subagent[] };
type Identity = { extensionVersion: number; launchToken: string | null };

export class Session {
	readonly tracker = new StateTracker();
	readonly lifetime = new AbortController();
	fast: boolean;
	/** CuePad 此刻的说明（`SessionBrief`），每次连上都交来；什么时候换上看 `brief.ts` */
	brief = "";
	readonly clients = new Set<net.Socket>();
	/** 主会话最后一次模型回合开始的时间（`turn_start` 的时刻）：CuePad 据此认出歇下时这一轮的回答读到没有。
	 * 取每个回合而不取 agent_start：一次运行里接着处理排队的话，最后的回答出自最后一个回合 */
	turnSince: number | null = null;
	opener: Opener | null = null;
	/** CuePad 交来的手动压缩：压着时活是它的，但不算说了一句，开轮者不变 */
	command: Opener | null = null;
	/** 处理函数正在跑的扩展命令。哪一轮是它开的，Pi 没有回执，按异步上下文认：处理函数等完别的再开的也在内，不开轮的命令（`/quota`）不沾后来的轮 */
	readonly commanding = new AsyncLocalStorage<{ opener: Opener | null }>();
	private lastSent: string;
	phase: Phase;
	since: number;
	busySince: number | null;
	private info: Info;
	/**
	 * 已交给 Pi、还没观察到对应用户消息事件的那句。message_end 先于文件写入，ACK 不是持久化证明。
	 * 超时或断连时 CuePad 看会话文件里有没有它，没有就再交（`takeAgain`）。
	 * 按交出先后排队：交出到落成之间宿主仍是空闲的，下一句照样交出，各认各的（`landed`）。
	 */
	readonly starting: Said[] = [];
	/** Cue 在会话有活时说的（在跑，或歇着等子代理交回）：在跑的等 Pi 做完手上这一步、下次请求模型前读到，停下不清它，留到下一轮开头落成。 */
	private readonly joining: Said[] = [];
	/** 收下了、却没轮到交给 Pi 的 Cue 的话（压缩时他停下、预检没过）：下一轮一开始并进去。 */
	private readonly held: Said[] = [];
	/** 同时只预检队首；预检中的消息也属于 pending，停止或结束会话可以一次收回整队。 */
	private dispatching = false;
	retrying: Ack | null = null;
	asking: Asking | null = null;
	/** 压缩开始时的粗状态与计时：压缩完（或失败、取消）回到同一个粗状态时，计时也回到那时的起点——
	 * 歇着时的手动压缩不是新的一轮，压完还是原来那次"做完了"，CuePad 不因此提示、也不算有新回复。 */
	beforeCompaction: Clock | null = null;
	/**
	 * 等着开新一轮的话（CuePad 送来的、会开一轮的命令），按到达先后。不用 Pi 的队列：
	 * followUp 只在一轮正常做完时读出、steer 等在跑的工具做完才读，停止既不清也不读它们，排着的话会一直卡住。
	 * 一次交一句：等着的还有下一句时，刚开始的这一轮（`agent_start`）照样先停下，每句都是新的一轮。
	 * 会话被关掉时等着的话随扩展实例丢掉，CuePad 会再交。
	 */
	readonly pending: Said[] = [];
	readonly draft = new Draft((message) => this.broadcast(message));
	readonly quota: QuotaFetcher;
	readonly idleExit = new IdleExit();
	readonly reload: SelfReload;

	readonly pi: ExtensionAPI;
	readonly ctx: ExtensionContext;
	private readonly firecode: Firecode;
	private readonly identity: Identity;

	constructor(pi: ExtensionAPI, ctx: ExtensionContext, firecode: Firecode, identity: Identity) {
		this.pi = pi;
		this.ctx = ctx;
		this.firecode = firecode;
		this.identity = identity;
		this.fast = this.branchFast();
		const kept = takeCarried(ctx.sessionManager.getSessionId());
		if (kept) {
			this.tracker.settled = kept.settled;
			this.tracker.outcome = kept.outcome;
			this.turnSince = kept.turnSince;
			this.opener = kept.opener;
		}
		const initial = this.state();
		this.phase = phaseOf(initial);
		const clock = kept?.clock.phase === this.phase ? kept.clock : null;
		this.since = clock?.since ?? Date.now();
		this.busySince = clock ? clock.busySince : this.phase === "working" ? this.since : null;
		this.lastSent = JSON.stringify(this.wireState(initial));
		this.info = {
			name: pi.getSessionName() ?? null,
			firstMessage: firstUserMessage(ctx.sessionManager.getEntries()),
			question: null,
			subagents: firecode.subagents,
			model: null, thinking: null, fast: this.fast, models: [], proofs: [],
			...contextInfo(pi, ctx),
			...commandInfo(pi),
		};
		this.quota = new QuotaFetcher(ctx, (quota) => this.reportQuota(quota));
		this.reload = new SelfReload(ctx, identity.extensionVersion, () => this.canReload(), (action) => this.runInternal(action));
	}

	private branchFast(): boolean {
		const entry = this.ctx.sessionManager.getBranch().findLast((item) => item.type === "custom" && item.customType === "cuepad-fast");
		return entry?.type === "custom" && entry.data === true;
	}

	followBranch() {
		this.fast = this.branchFast();
		this.updateInfo({ fast: this.fast });
	}

	setFast(fast: boolean) {
		if (this.fast === fast) return;
		this.fast = fast;
		this.pi.appendEntry("cuepad-fast", fast);
		this.updateInfo({ fast });
	}

	get firstMessage() { return this.info.firstMessage; }

	state() { return this.tracker.derive(this.firecode.waiting); }

	write(socket: net.Socket, message: object) {
		if (!socket.destroyed) socket.write(JSON.stringify(message) + "\n");
	}

	broadcast(message: object) {
		for (const client of this.clients) this.write(client, message);
	}

	/** 他说了一句，这一轮从它起算，随后 `commit`。会话在忙时说的，计时不重起就把上一轮也算进来。CuePad 交的带着 `opener`，终端里打的说不出是哪句。 */
	openRound(opener = this.opener) {
		this.opener = opener;
		this.busySince = Date.now();
	}

	/** 没有客户端时只维护状态与计时，不做任何 I/O。 */
	commit(resume?: Clock) {
		const current = this.state();
		const next = phaseOf(current);
		if (next !== this.phase) {
			const now = Date.now();
			this.since = resume?.phase === next ? resume.since : now;
			this.busySince = resume?.phase === next ? resume.busySince : next === "working" || next === "waiting" ? this.busySince ?? now : null;
			this.phase = next;
			this.idleExit.follow(this.phase, this.joining.length + this.held.length > 0);
			this.reload.whenIdle();
		}
		const state = this.wireState(current), sent = JSON.stringify(state);
		if (sent === this.lastSent) return;
		this.lastSent = sent;
		this.broadcast({ t: "state", state });
	}

	private wireState(current = this.state()) {
		return { ...current, since: this.since, busySince: this.busySince, turnSince: this.turnSince, opener: this.opener, command: this.command };
	}

	/** 重新载入时交给下一个实例的（`carryOver`）。 */
	carried(): Carried {
		const { settled, outcome } = this.tracker;
		return { settled, outcome, turnSince: this.turnSince, opener: this.opener, clock: { phase: this.phase, since: this.since, busySince: this.busySince } };
	}

	private canReload() {
		return !this.lifetime.signal.aborted && (this.phase === "idle" || this.phase === "error") && !this.asking && !this.ctx.hasPendingMessages() && this.unlanded.length === 0;
	}

	/** 只发变了的那几项：模型表（几百个）与命令清单很大，上下文用量每轮都变，不能每次带上整份。
	 * 没出现的键表示不变，null 是新值；hello 带全部。 */
	updateInfo(changes: Partial<Info>) {
		const changed: Partial<Info> = {};
		for (const key of Object.keys(changes) as (keyof Info)[]) {
			if (JSON.stringify(changes[key]) !== JSON.stringify(this.info[key])) Object.assign(changed, { [key]: changes[key] });
		}
		if (Object.keys(changed).length === 0) return;
		this.info = { ...this.info, ...changed };
		this.broadcast({ t: "info", ...changed });
		if (changed.models || changed.model) this.quota.capabilities(this.info.models, this.info.model?.provider);
	}

	refreshContext() {
		this.updateInfo(contextInfo(this.pi, this.ctx));
	}

	/** 命令清单只会在会话载入（`session_start`，含重载）和资源扩展后变；后者发生在 `session_start`
	 * 之后且没有事件，所以每次提交消息前（`before_agent_start`）取一次，而不是每一轮（`turn_end`）。 */
	async refreshCommands() {
		this.updateInfo({ ...commandInfo(this.pi), ...await modelInfo(this.pi, this.ctx) });
	}

	/** 额度不属于会话、属于账号：每次观测都发给所有客户端，由 CuePad 记到账号上。
	 * 不在这里去重：值没变的观测也说明刚观测过，"更新于"要跟上；写不写库只由 CuePad 定（`CueStore.recordQuota`）。
	 * 回复实际用的授权扩展拿不到：回合前已报告的分区与收到回复后重新解析的一致才归到它；两次之间换了账号或令牌就丢掉这次并重报模型身份，
	 * 不把新账号的用量记到旧账号上，也不把旧回复归到新授权。解析不挡回复流。 */
	observeQuota(provider: string, windows: QuotaWindow[], complete: boolean) {
		const model = this.ctx.model;
		const before = this.info.model?.provider === provider ? this.info.model.account : null;
		if (windows.length === 0 || model?.provider !== provider || before?.kind !== "oauth" || before.source || !before.scope) return;
		const receivedAt = Date.now() / 1000;
		const refreshModels = () => void modelInfo(this.pi, this.ctx).then((info) => this.updateInfo(info));
		void account(this.ctx, model).then(({ identity }) => {
			if (identity.kind !== before.kind || identity.scope !== before.scope || identity.source) return refreshModels();
			this.reportQuota({ provider, account: before, status: "observed", windows, complete, observedAt: receivedAt, requestedAt: receivedAt });
		}, refreshModels);
	}

	/** 提供方第一次成功回复，或回复开始、不再带 Magpie 头：重报模型身份，额度状态跟着报一次（只有 Magpie 才去问它的额度接口）。 */
	async followGateway(provider: string) {
		this.updateInfo(await modelInfo(this.pi, this.ctx));
		if (this.clients.size > 0) void this.quota.fetchProvider(provider);
	}

	reportQuota(quota: Quota) {
		if (this.clients.size === 0) return;
		this.broadcast({ t: "quota", ...quota });
	}

	async hello() {
		this.updateInfo(await modelInfo(this.pi, this.ctx));
		return {
			t: "hello",
			extensionVersion: this.identity.extensionVersion,
			sessionId: this.ctx.sessionManager.getSessionId(),
			sessionFile: this.ctx.sessionManager.getSessionFile() ?? null,
			pid: process.pid,
			cwd: this.ctx.cwd,
			state: this.wireState(),
			launchToken: this.identity.launchToken,
			...this.info,
		};
	}

	private get unlanded() { return [...this.pending, ...this.starting, ...this.joining, ...this.held]; }

	/** 同一个编号又交来，不再开一轮（README「协议」） */
	private takeAgain({ id, ack }: Said) {
		const mine = id && this.unlanded.find((said) => said.id === id);
		if (mine && mine.ack) mine.ack = ack;
		else if (mine) ack?.({ ok: true, joined: true });
		else if (id && hasLanded(this.ctx, id)) ack?.({ ok: true });
		else return false;
		return true;
	}

	/** 所有新一轮请求先入同一队列；预检、等待宿主歇下、交出之间不转移到隐形等待队列。 */
	startRound(said: Said) {
		if (this.takeAgain(said)) return;
		this.pending.push(said);
		if (said.cue && (this.working || !this.ctx.isIdle() || this.starting.length > 0)) this.accept(said);
		this.submitPending();
	}

	/** 有一轮的活在办：在跑，或歇着等子代理交回、等你回答 */
	private get working() {
		return this.phase === "working" || this.phase === "waiting";
	}

	/** Cue 的话收下就回：轮到它要等会话手上那一步、那次压缩做完，可能要几分钟 */
	private accept(said: Said) {
		said.ack?.({ ok: true, joined: true });
		said.ack = undefined;
	}

	/** CuePad 交给了 Pi、还没落成的 */
	awaits(text: string) {
		return [...this.starting, ...this.joining].some((said) => said.text === text);
	}

	/** 他在手动压缩、他刚交出的一句还没落成时，Cue 的话等着；他的照常办 */
	private next() {
		return this.command || this.starting.length > 0 ? this.pending.find((said) => !said.cue) : this.pending[0];
	}

	private async dispatchNext() {
		if (this.dispatching || this.reload.running || this.lifetime.signal.aborted) return;
		const said = this.next();
		if (!said) return;
		const take = () => this.pending.splice(this.pending.indexOf(said), 1);
		this.dispatching = true;
		try {
			const failure = await preflight(this.ctx);
			// 等预检时可能已停止、结束或换了会话；被移出的请求已经收尾，不能再确认或交出。
			if (this.reload.running || this.lifetime.signal.aborted || !this.pending.includes(said)) return;
			if (failure) {
				take();
				this.reportFailure(failure.detail);
				this.refuse(said, failure.code);
				return;
			}
			// 预检后的当下状态决定下一步；判断与交出之间没有 await，不依赖过去发过的歇下事件。
			const idle = this.ctx.isIdle();
			if (!idle && !said.cue) return this.stopRound();
			if (!idle && !this.tracker.active) return; // 在压缩，压完再来（`finishCompaction`）
			take();
			this.submit(said, said.cue && this.working ? this.joining : this.starting);
		} finally {
			this.dispatching = false;
			if (this.next() !== said) this.submitPending();
			this.reload.whenIdle();
		}
	}

	/** `starting`：以这句开新一轮；`joining`：并进会话手上的活。 */
	private submit(said: Said, waiting: Said[]) {
		const joins = waiting === this.joining;
		waiting.push(said);
		try {
			if (said.note) this.pi.sendMessage({ customType: "cuepad-note", content: said.note, display: false }, { deliverAs: joins ? "steer" : "nextTurn" });
			this.pi.sendUserMessage(said.content, { deliverAs: joins ? "steer" : undefined, expandPromptTemplates: said.expand });
		} catch (error) {
			waiting.splice(waiting.indexOf(said), 1);
			this.reportFailure(reason(error));
			return this.refuse(said, `failed: ${reason(error)}`);
		}
		if (joins) this.accept(said);
	}

	async prepare(ack?: Ack) {
		const failure = await preflight(this.ctx);
		if (this.lifetime.signal.aborted) return false;
		if (!failure) return true;
		this.reportFailure(failure.detail);
		ack?.({ ok: false, error: failure.code });
		return false;
	}

	/** 只上报实际观察到的错误；宿主仍忙时不能用另一个操作的错误盖掉当前轮。 */
	reportFailure(error: string) {
		this.ctx.ui.notify(error, "error");
		if (!this.ctx.isIdle()) return;
		this.tracker.active = this.pending.length > 0;
		this.tracker.settled = this.tracker.outcome = { kind: "error", error };
		this.commit();
		this.submitPending();
	}

	/** 下一轮事件循环再看：压缩完成事件早于 Pi 收起压缩标记。 */
	submitPending() {
		if (this.pending.length === 0) return;
		this.later("等着的话", () => {
			void this.dispatchNext().catch((error) => this.reportFailure(reason(error)));
		});
	}

	/** 普通停止清空尚未交出的整队，包含正在预检的队首；按回合停止不调用它。 */
	abortQueued() {
		for (const said of this.pending.splice(0)) this.refuse(said, "failed: aborted before it started");
	}

	/** 没交成。已经回过收下的（`accept`）留到下一轮。 */
	private refuse(said: Said, error: string) {
		if (said.ack) said.ack({ ok: false, error });
		else this.held.push(said);
	}

	joinHeld() {
		for (const said of this.held.splice(0)) this.submit(said, this.joining);
	}

	/** 先交的先认，文字要整句相同：带图的 Pi 把图缩小或转格式时在原文后空一行附上说明（`原文\n\n[Image: …]`，Pi 的 `_normalizePromptImages`）；模板与 skill 落成的是展开后的文字，认不出原话，
	 * 取最早的：交出后的第一条你的消息就当是它。
	 * 排在它前面的没认到的就是没落成（别的扩展在 input 里接走、交出后被拒收），不再等：回未知，CuePad 不重发。 */
	landed(text: string): { said: Said; opens: boolean } | undefined {
		const same = (said: Said) => said.expand || text === said.text || (typeof said.content !== "string" && text.startsWith(`${said.text}\n\n`));
		const at = this.starting.findIndex(same);
		if (at < 0) {
			const joined = this.joining.findIndex(same);
			return joined < 0 ? undefined : { said: this.joining.splice(joined, 1)[0]!, opens: false };
		}
		const [said, ...lost] = this.starting.splice(0, at + 1).reverse();
		for (const gone of lost) gone.ack?.({ ok: false, error: "failed: not delivered to the session" });
		return { said: said!, opens: true };
	}

	/**
	 * Pi 的 `ctx.abort()`，与在 Pi 里按 Esc 同一能力（也停手动压缩），只中止指挥官自己正在跑的回合，会话随后以"被中止"歇下；FireCode 的子代理是独立会话，不受影响。
	 * 等你回答的弹窗先取消，否则这一轮会一直卡在等你。
	 */
	stopRound() {
		this.asking?.dismiss?.();
		if (this.ctx.isIdle()) return;
		this.tracker.stopped = true;
		this.ctx.abort();
	}

	// 失败也可能早于 session_before_compact；自动压缩的结果留到真正 settled，取消不改写原结果。
	finishCompaction(error?: string) {
		if (error) this.tracker.settled = this.tracker.outcome = { kind: "error", error };
		if (!this.tracker.compacting) {
			if (error) this.commit();
			return;
		}
		const resume = this.beforeCompaction ?? undefined;
		this.beforeCompaction = null;
		this.tracker.compacting = false;
		this.commit(resume);
		this.submitPending();
	}

	/** 下一轮事件循环再触发：重载、新会话会拆掉本扩展实例并关掉连接，`ack` 要先写出去。扩展命令在 Pi 里先于"会话正忙"的检查执行，忙时也立即执行。 */
	runInternal(action: string) {
		return this.later("会话操作", () => this.pi.sendUserMessage(`/${INTERNAL_COMMAND} ${action}`, { expandPromptTemplates: true }));
	}

	/** `sendUserMessage` 不返回结果：异步的失败 Pi 报在它自己的界面里；同步抛出的（本扩展实例已被换掉等）
	 * 在这里报，不让它在事件循环里成为未捕获的异常。 */
	private later(what: string, action: () => void) {
		return setImmediate(() => {
			if (this.lifetime.signal.aborted) return;
			try {
				action();
			} catch (error) {
				this.reportFailure(`CuePad：${what}没交给 Pi：${reason(error)}`);
			}
		});
	}
}
