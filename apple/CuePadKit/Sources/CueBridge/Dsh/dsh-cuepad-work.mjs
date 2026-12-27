// 会话在办的活（`dsh-cuepad.mjs` 用）：一段活从一句话、一条命令，或它自己醒来（后台命令做完了，dsh 叫醒它）起，到都歇下为止——
// 它自己、自动一轮接一轮往下做的目标、派出的子代理。
//   `say(agent, compose)`：`compose()` 写好他的这句话（dsh 的消息），交给它
//   `command(agent, execute)`：办一条命令，`execute(signal)`
//     两样都到都歇下才有结果，没做成抛出原因（命令回错误、模型出错、目标做不下去），被停下的是 `cancelled`
//   `cancel(agent, superseded)`：停下。`superseded` 是他说了下一句：只停它自己与目标，子代理接着干，它还没看到的（子代理交回的结果、上一句）
//     留着，和下一句一起请求模型；否则连子代理一起停，都停了在办的那一段才有结果
//   `woke(agent, run)`：CuePad 开的会话（`open`）没有谁开口自己动起来了，`run` 是这一段
// 只用 dsh 核心的接口（名册、收件箱、取消、歇下、每步之前的钩子）；子代理模块的接口跟着版本改名、删减，等子代理交回那一处认不出就不等，不报错。

export function inProgress(ctx, woke) {
  /** CuePad 开的会话（子代理也是 Agent，不在里面） */
  const opened = new WeakSet();
  /** 在办的那一段活：会话 → 停下它 */
  const runs = new Map();
  let changed = Promise.withResolvers();
  for (const event of ["agent/status", "goal/changed", "goal/activation-changed"]) {
    ctx.on(event, () => { changed.resolve(); changed = Promise.withResolvers(); });
  }

  /** 在停时是停完的那一刻。停着时谁都不迈步，不管被谁叫醒 */
  let halting;
  ctx.on("agent/pre-step", (step, next) => (halting ? { kind: "reject" } : next()));
  const halt = (agent) => (halting ??= stopAll(agent).finally(() => { halting = undefined; }));
  /** 停下这个会话与它派出的子代理（一个进程只开一个会话，在的都是它的） */
  const stopAll = async (agent) => {
    for (const each of ctx.agents.list()) each.cancel({ kind: "user" });
    do { await agent.whenIdle(); } while (agent.status === "running");
    // 子代理停下时各给它留一句“被停下了”：占住它等它们交回，再清空收件箱，不叫醒它、也不混进他的下一句
    await agent.runMaintenance(async () => {
      await handedBack(ctx, agent);
      agent.cancel({ kind: "user" });
    });
  };

  /** 它从收件箱取走了、还没写进对话的：这一步被停下，谁也没见过它们 */
  const taken = new Map();
  ctx.on("agent/inbox/claimed", ({ agent, message }) => { if (opened.has(agent)) taken.set(message.id, message); });
  ctx.on("session/event", (session, event) => {
    if (event.type === "user/message") taken.delete(event.data.id);
    if (event.type === "turn/end" && opened.has(ctx.agents.get(session.id))) taken.clear();
  });
  /** 停下它手上这一步，它还没看到的放回去（dsh 的取消清空收件箱）。目标自动往下做的那句不留：目标已经停了 */
  const interrupt = (agent) => {
    const waiting = [...agent.inbox.nextStep, ...agent.inbox.nextTurn];
    const unseen = new Map([...taken, ...waiting.map((message) => [message.id, message])]);
    agent.cancel({ kind: "user" });
    for (const message of unseen.values()) if (message.source.kind !== "goal") agent.inject(message);
  };
  /** 它停下手上这一步的那一刻当场做 `then`：再晚一拍，它可能又被交回的结果叫醒了 */
  const onceIdle = (agent, then) => {
    const unwatch = ctx.on("agent/status", (change) => {
      if (change.agent !== agent || change.status !== "idle") return;
      unwatch();
      then();
    });
  };

  const run = async (agent, hand) => {
    const stop = new AbortController(), left = Promise.withResolvers();
    let end, blocked, halted;
    const watching = [
      ctx.on("session/event", (session, event) => { if (session === agent.session && event.type === "turn/end") end = event.data.reason; }),
      ctx.on("goal/changed", (goal) => { if (goal.agent === agent) blocked = goal.change.operation === "block" ? goal.change.goal.blockedReason : undefined; }),
    ];
    const rest = async () => {
      do {
        await agent.whenIdle();
        const joined = await handedBack(ctx, agent);
        // 两轮之间歇着，目标还在自动往下做：等下一轮开始
        if (!joined && agent.status === "idle" && pursuing(ctx, agent)) await changed.promise;
      } while (agent.status === "running" || pursuing(ctx, agent));
    };
    const cancel = (superseded) => {
      stop.abort();
      ctx.get("goals")?.disarm(agent);
      if (!superseded) return void (halted = halt(agent));
      interrupt(agent);
      // 压缩着的它也报 idle
      if (agent.status === "idle") left.resolve(agent.whenIdle());
      else onceIdle(agent, left.resolve);
    };
    runs.set(agent, cancel);
    try {
      // 被取消的命令当场就回，它起的压缩还在收尾：做没做成都等到歇下
      const [done] = await Promise.allSettled([hand(stop.signal, () => halted !== undefined)]);
      await Promise.race([rest(), left.promise]);
      await halted;
      if (stop.signal.aborted) return { stopReason: "cancelled" };
      if (done.status === "rejected") throw done.reason;
      if (end?.kind === "error") throw failure(`turn failed: ${end.error.message}`, internal);
      if (blocked) throw failure(blocked.message, internal);
      return { stopReason: "end_turn" };
    } finally {
      for (const unwatch of watching) unwatch();
      // 它自己醒来的那一段可能已被他的一句话接手
      if (runs.get(agent) === cancel) runs.delete(agent);
    }
  };
  ctx.on("agent/status", ({ agent, status }) => {
    if (status === "running" && opened.has(agent) && !runs.has(agent)) woke(agent, run(agent, async () => {}));
  });

  return {
    open: (agent) => opened.add(agent),
    say: (agent, compose) => run(agent, async (signal, stopped) => {
      const message = await compose();
      await halting;
      if (stopped()) return;
      if (signal.aborted) return agent.inject(message);
      if (agent.status === "idle") return agent.steer(message);
      // 它被交回的结果叫醒着：先进收件箱再等它歇下叫醒它，这中间又被下一句接手也不丢
      interrupt(agent);
      agent.inject(message);
      await agent.whenIdle();
      if (!signal.aborted && agent.inbox.remove(message.id)) agent.steer(message);
    }),
    command: (agent, execute) => run(agent, async (signal) => {
      await halting;
      if (agent.status === "idle") return execute(signal);
      interrupt(agent);
      return new Promise((resolve) => { onceIdle(agent, () => resolve(execute(signal))); });
    }),
    cancel(agent, superseded) {
      const cancel = runs.get(agent);
      if (cancel) cancel(superseded);
      // 他刚说了下一句又按停止：那句还没交来，子代理还在干
      else if (!superseded) halt(agent);
    },
  };
}

/** 等它派出还在干的子代理都交回；等到了谁就回 true。dsh 0.3 改叫 `waitForTreeWork` */
async function handedBack(ctx, agent) {
  const subagents = ctx.get("subagents");
  return (subagents?.waitForTreeWork ?? subagents?.waitForChildren)?.call(subagents, agent);
}

/** 目标在自动一轮接一轮地做（`goal-round-driver`） */
function pursuing(ctx, agent) {
  const goal = ctx.get("goals")?.get(agent);
  return goal?.phase === "active" && goal.activation === "armed";
}

/** 没做成（JSON-RPC 的 internal error，同 dsh-acp） */
export const internal = -32603;

export function failure(message, code = -32000) {
  return Object.assign(new Error(message), { code });
}
