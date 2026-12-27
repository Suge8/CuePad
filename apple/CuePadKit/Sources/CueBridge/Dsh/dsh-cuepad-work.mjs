// 会话在办的活（`dsh-cuepad.mjs` 用）：一段活从一句话、一条命令，或它自己醒来（后台命令做完了，dsh 叫醒它）起，到都歇下为止——
// 它自己、自动一轮接一轮往下做的目标、派出的子代理。dsh-acp 只管到它自己那一轮。
//   `run(agent, work)`：`work(signal)` 交出这句或这条命令；到都歇下才有结果，没做成抛出原因（模型出错、目标做不下去），被停下是 `cancelled`
//   `cancel(agent, superseded)`：停下在办的这一段，`run` 等都停了才有结果；没有在办的就什么都不做
//   `woke(agent, run)`：CuePad 开的会话（`open`）没有谁开口自己动起来了，`run` 是这一段
// 只用 dsh 核心的接口（名册、取消、歇下、每步之前的钩子）；子代理模块的接口跟着版本改名、删减，等子代理交回那一处认不出就不等，不报错。

export function inProgress(ctx, woke) {
  /** 停下这个会话与它派出的子代理（一个进程只开一个会话，在的都是它的）。停着时谁都不迈步，不管被谁叫醒 */
  let halting = false;
  ctx.on("agent/pre-step", (step, next) => (halting ? { kind: "reject" } : next()));
  const halt = async (agent) => {
    halting = true;
    try {
      for (const each of ctx.agents.list()) each.cancel({ kind: "user" });
      do { await agent.whenIdle(); } while (agent.status === "running");
      // 子代理停下时各给它留一句“被停下了”：占住它等它们交回，再清空收件箱，不叫醒它、也不混进他的下一句
      await agent.runMaintenance(async () => {
        await handedBack(ctx, agent);
        agent.cancel({ kind: "user" });
      });
    } finally {
      halting = false;
    }
  };

  /** CuePad 开的会话（子代理也是 Agent，不在里面） */
  const opened = new WeakSet();
  /** 在办的那一段活（`run`）：会话 → 停下它 */
  const runs = new Map();
  let changed = Promise.withResolvers();
  for (const event of ["agent/status", "goal/changed", "goal/activation-changed"]) {
    ctx.on(event, () => { changed.resolve(); changed = Promise.withResolvers(); });
  }
  const run = async (agent, work) => {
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
    /** 他说了下一句（`superseded`）就只停它自己和目标，子代理接着干，结果交给下一句那一段；否则都停 */
    const cancel = (superseded) => {
      stop.abort();
      ctx.get("goals")?.disarm(agent);
      if (!superseded) return void (halted ??= halt(agent));
      agent.cancel({ kind: "user" });
      // 压缩着的它也报 idle
      if (agent.status === "idle") left.resolve(agent.whenIdle());
      else watching.push(ctx.on("agent/status", (change) => { if (change.agent === agent && change.status === "idle") left.resolve(); }));
    };
    runs.set(agent, cancel);
    try {
      // 被取消的命令当场就回，它起的压缩还在收尾：做没做成都等到歇下
      const [done] = await Promise.allSettled([work(stop.signal)]);
      await Promise.race([rest(), left.promise]);
      await halted;
      if (stop.signal.aborted) return { stopReason: "cancelled" };
      if (done.status === "rejected") throw done.reason;
      if (end?.kind === "error") throw failure(`turn failed: ${end.error.message}`, internal);
      if (blocked) throw failure(blocked.message, internal);
      return done.value;
    } finally {
      for (const unwatch of watching) unwatch();
      // 它自己醒来的那一段可能已被他的一句话接手
      if (runs.get(agent) === cancel) runs.delete(agent);
    }
  };
  ctx.on("agent/status", ({ agent, status }) => {
    if (status === "running" && opened.has(agent) && !runs.has(agent)) woke(agent, run(agent, async () => {}));
  });
  return { open: (agent) => opened.add(agent), run, cancel: (agent, superseded) => runs.get(agent)?.(superseded) };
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
